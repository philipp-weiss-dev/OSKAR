#if canImport(MusicUnderstanding)
import AVFoundation
import MusicUnderstanding

/// Hört Musik mit und macht daraus einen `DanceState`: einzelne Klänge, Drop und Spannung sofort (`DanceHearing`), Takt und
/// Instrumente alle paar Sekunden aus dem zuletzt Gehörten. Der Ton bleibt nur im Arbeitsspeicher (höchstens `window`
/// Sekunden) und wird laufend überschrieben. Woher er kommt, ist egal – so lässt sich alles auch mit einer Datei prüfen.
@available(macOS 27.0, iOS 27.0, *)
final class DanceEar: @unchecked Sendable {
    static let window = 12.0
    /// Ab so viel Ton lohnt die erste Analyse (mit drei Sekunden ist der Takt oft noch falsch).
    static let enough = 4.0

    let rate: Double
    private let lock = NSLock()
    private var ring: [Float]
    private var pos = 0, filled = 0
    /// Wann der letzte Abtastwert im Ring gespielt wurde.
    private var end: Double = 0
    private var silent = 0
    private var hearing: DanceHearing
    private var recall: DanceRecall
    private var state = DanceState()
    /// Takt und Takt-Eins über den ganzen Song hinweg.
    private var count = DanceCount()
    /// So oft hintereinander war gar kein Takt zu finden.
    private var misses = 0
    /// Break, den nur die Instrumentenerkennung bemerkt hat (der Bassbereich war nie leer).
    private var quietDrums = false
    /// Zählt Neuanfänge: Ergebnisse aus dem vorigen Song werden verworfen.
    private var era = 0
    private var keyAt: Double?
    private var seeded = false

    init(rate: Double) {
        self.rate = rate
        ring = [Float](repeating: 0, count: Int(rate * Self.window))
        hearing = DanceHearing(rate: rate)
        recall = DanceRecall(rate: rate)
    }

    var current: DanceState { lock.withLock { state } }
    /// Der Bass ist ungewöhnlich lange weg – gleich nachhören, ob es ein Break ist.
    var needsVerdict: Bool { lock.withLock { hearing.suspectedAt != nil } }
    /// Sekunden Ton, die gerade zur Verfügung stehen.
    var available: Double { lock.withLock { Double(filled) / rate } }

    /// Neuer Song: alles neu lernen. `seed` legt seine Moves fest (nil = unbekannt, dann nach Klang).
    func begin(seed: UInt64?) {
        lock.withLock { recall.forget(); reset(song: true); if let seed { state.moves = SignatureMoves(seed: seed); seeded = true } }
    }

    /// `song`: Es beginnt ein neuer Song. Nach einer Pause gilt der Vergleich mit seinen lautesten Stellen weiter.
    private func reset(song: Bool) {
        filled = 0; misses = 0; count = DanceCount(); quietDrums = false; keyAt = nil; seeded = false; era += 1
        hearing = DanceHearing(rate: rate, energy: song ? DanceEnergy(from: hearing.energy.value) : hearing.energy)
        recall.pause()   // die Abschnitte gehören zum Song und bleiben über eine Pause bekannt
        state = DanceState(energy: state.energy, heardAt: state.heardAt)
    }

    /// Vom Audio-Thread. `endsAt`: wann der letzte Wert gespielt wird.
    func feed(_ p: UnsafeBufferPointer<Float>, endsAt: Double) {
        lock.lock(); defer { lock.unlock() }
        var loud: Float = 0
        for (i, v) in p.enumerated() {
            ring[pos] = v
            pos += 1; if pos == ring.count { pos = 0 }
            loud = max(loud, abs(v))
            if hearing.push(v) { take(hearing.step(at: endsAt - Double(p.count - 1 - i) / rate)) }
        }
        recall.hear(p, endsAt: endsAt, grid: state.grid)
        state.section = recall.section
        filled = min(ring.count, filled + p.count)
        end = endsAt
        if loud > 0.0005 { silent = 0; state.heardAt = endsAt } else { silent += p.count }
        // Pause: Beim Weiterspielen neu lernen, statt über die Lücke hinweg zu rechnen. Die Moves gehören zum Song und bleiben.
        if silent > Int(rate), filled > 0 {
            let moves = state.moves, known = seeded
            reset(song: false); state.moves = moves; seeded = known
        }
    }

    private func take(_ r: (events: [DanceHearing.Event], level: DanceState.Level?)) {
        for e in r.events {
            switch e {
            case .hit(let h): state.hits.append(h)
            case .drop(let at, let size):
                state.dropAt = at; state.dropSize = size; state.breakAt = nil; quietDrums = false
            case .suspectBreak: break
            }
        }
        guard let l = r.level else { return }
        state.levels.append(l); state.energy = l.energy
        if state.levels.count > 100 { state.levels.removeFirst(50) }
        if let first = state.hits.first, l.at - first.at > 1.5 { state.hits.removeAll { l.at - $0.at > 1.2 } }
        let major = state.character.major
        state.character = hearing.character; state.character.major = major
        if state.breakAt != nil, !quietDrums, !hearing.resting { state.breakAt = nil }
        // Song unbekannt: nach zehn Sekunden Moves aus dem groben Klang wählen
        if !seeded, state.character.known >= 1, let g = state.grid {
            let c = state.character
            state.moves = SignatureMoves(seed: UInt64((60 / g.period / 4).rounded()) &* 31 &+ UInt64(c.depth * 3) &* 7 &+ UInt64(c.density * 3))
            seeded = true
        }
    }

    /// Letzte Sekunden analysieren. `quick`: nur Instrumente (halbe Rechenzeit), um einen vermuteten Break zu prüfen.
    /// `false`, wenn noch zu wenig zu hören war.
    @discardableResult
    func analyze(quick: Bool = false) async -> Bool {
        // Findet sich im langen Fenster kein Takt, steckt oft noch der Übergang darin – dann nur das Neueste nehmen
        let most = quick ? 8 : lock.withLock { misses > 0 } ? 5 : Self.window
        guard let s = snapshot(most: most, least: quick ? 2 : Self.enough) else { return false }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return false }
        let suspected = lock.withLock { hearing.suspectedAt != nil }
        let samples = quick || suspected ? evened(s.samples) : s.samples
        let stream = AsyncStream<AVReadOnlyAudioPCMBuffer> { c in
            var i = 0
            while i < samples.count {
                let n = min(8192, samples.count - i)
                guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
                b.frameLength = AVAudioFrameCount(n)
                samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + i, count: n) }
                c.yield(AVReadOnlyAudioPCMBuffer(copying: b))
                i += n
            }
            c.finish()
        }
        // Die Tonart kostet am meisten und ändert sich kaum: nur einmal pro Song
        let length = Double(samples.count) / rate
        let wantsKey = !quick && length >= Self.window - 0.1 && lock.withLock { keyAt == nil }
        let what: Set<AnalysisType> = quick ? [.instrumentActivity] : wantsKey ? [.rhythm, .instrumentActivity, .key] : [.rhythm, .instrumentActivity]
        guard let r = try? await MusicUnderstandingSession(audioProvider: stream).analyze(for: what) else {
            if quick { lock.withLock { if s.era == era { _ = hearing.confirmBreak(false, at: end) } } }
            return false
        }
        func mean(_ i: InstrumentActivityResult.Instrument, _ from: Double, _ to: Double) -> Float {
            let v = (r.instrumentActivity?.activity[i] ?? []).filter { $0.time.seconds >= from && $0.time.seconds < to }.map(\.value)
            return v.isEmpty ? 0 : v.reduce(0, +) / Float(v.count)
        }
        let grid = r.rhythm.flatMap { BeatGrid.fit(beats: $0.beats.map { $0.seconds + s.start }, bars: $0.bars.map { $0.seconds + s.start }) }
        let now = (vocal: mean(.vocal, length - 0.6, length + 1), drum: mean(.drum, length - 0.5, length + 1), bass: mean(.bass, length - 0.6, length + 1))
        let wereDrums = mean(.drum, max(0, length - 8), length - 2)
        // Außerhalb der Sperre mitzählen, damit der Ton nicht warten muss
        var count = lock.withLock { self.count }
        if !quick { count.listen(grid, bars: r.rhythm?.bars.map { $0.seconds + s.start } ?? [], drums: mean(.drum, length - 4, length + 1), samples: s.samples, start: s.start, rate: rate) }
        let counted = count
        let minor = r.key?.ranges.max { $0.range.duration.seconds < $1.range.duration.seconds }.map { $0.value.mode == .minor }

        lock.withLock {
            guard s.era == era, filled > 0 else { return }   // inzwischen neuer Song oder Pause
            state.vocals = now.vocal; state.drums = now.drum; state.bass = now.bass
            if let minor { state.character.major = minor ? -1 : 1; keyAt = end }
            let gone = length > 3 && wereDrums > 0.25 && now.drum < 0.4 * wereDrums
            if let at = hearing.suspectedAt {
                if hearing.confirmBreak(gone, at: end) { state.breakAt = at; quietDrums = false }
            } else if state.breakAt == nil, !quick, wereDrums > 0.3, now.drum < 0.2 * wereDrums, now.bass < 0.2 {
                state.breakAt = end; quietDrums = true
            } else if quietDrums, now.drum > 0.3 { state.breakAt = nil; quietDrums = false }
            if !quick {
                // Kein Takt zu finden (Übergang, Rubato): altes Raster behalten
                misses = grid == nil ? (misses + 1) % 5 : 0
                self.count = counted; state.grid = counted.grid; state.oneSure = counted.sure
                hearing.grid = counted.grid; hearing.oneSure = counted.sure
            }
        }
        return true
    }

    /// Lautstärke angleichen (halbe Sekunden, höchstens achtfach): Leiser gedrehte Musik sähe sonst aus, als fehle das Schlagzeug.
    private func evened(_ x: [Float]) -> [Float] {
        let n = max(1, Int(rate / 2)), blocks = max(1, x.count / n)
        let loud = (0..<blocks).map { b in
            let r = (b * n)..<(b == blocks - 1 ? x.count : (b + 1) * n)
            return (r.reduce(Float(0)) { $0 + x[$1] * x[$1] } / Float(max(1, r.count))).squareRoot()
        }
        guard let top = loud.max(), top > 1e-4 else { return x }
        let gain = loud.map { min(8, top / max(1e-4, $0)) }
        return x.indices.map { i in
            let at = max(0, min(Float(blocks - 1), Float(i) / Float(n) - 0.5)), a = Int(at), t = at - Float(a)
            return max(-1, min(1, x[i] * (gain[a] * (1 - t) + gain[min(blocks - 1, a + 1)] * t)))
        }
    }

    private func snapshot(most: Double, least: Double) -> (samples: [Float], start: Double, era: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard filled >= Int(rate * least) else { return nil }
        let count = min(filled, Int(rate * most))
        var out = [Float](); out.reserveCapacity(count)
        let first = (pos - count + ring.count) % ring.count
        if first + count <= ring.count { out += ring[first..<first + count] }
        else { out += ring[first...]; out += ring[..<(first + count - ring.count)] }
        return (out, end - Double(count) / rate, era)
    }
}
#endif
