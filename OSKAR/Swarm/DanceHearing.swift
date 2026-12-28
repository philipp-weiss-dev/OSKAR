import Foundation

/// Hört einzelne Klänge im laufenden Ton, ohne in die Zukunft zu schauen: Drei Bänder (Bass, Mitten, Höhen) laufen durch
/// einfache Filter, alle 5 ms wird nachgesehen, ob ein Pegel ruckartig steigt. Maßstab ist immer der Song selbst, nicht
/// seine Lautstärke.
struct DanceHearing {
    struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, z1 = 0.0, z2 = 0.0
        init(_ f: Double, high: Bool, rate: Double) {
            let w = 2 * Double.pi * f / rate, c = cos(w), al = sin(w) / (2 * 0.7071), a0 = 1 + al
            b0 = (high ? 1 + c : 1 - c) / 2 / a0; b1 = (high ? -(1 + c) : 1 - c) / a0; b2 = b0
            a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y
            return y
        }
    }
    /// Hüllkurve eines Bands: sofort hoch, langsam herunter.
    struct Band {
        var f1: Biquad, f2: Biquad, f3: Biquad?
        var env = 0.0
        let fall: Double
        mutating func run(_ x: Double) {
            var y = f2.run(f1.run(x))
            if f3 != nil { y = f3!.run(y) }
            env = max(abs(y), env * fall)
        }
    }
    /// Ruckartiger Anstieg, gemessen am lautesten Anstieg und Pegel der letzten Sekunden.
    struct Onset {
        var norm = 1e-4, peak = 0.0, since = 99
        var hist = [Double](repeating: 0, count: 6)
        let floor: Double, share: Double
        static let keep = exp(-0.005 / 5.0)
        var level: Double { hist[5] }
        mutating func step(_ e: Double) -> (rise: Double, hit: Bool) {
            norm = max(e, norm * Self.keep, 1e-4)
            let l = e / norm, r = l - hist.min()!
            for i in 0..<5 { hist[i] = hist[i + 1] }
            hist[5] = l
            peak = max(r, peak * Self.keep); since += 1
            guard r > max(floor, share * peak), since > 18 else { return (r, false) }
            since = 0
            return (r, true)
        }
    }

    enum Event: Equatable {
        case hit(DanceHit)
        /// Nach einer echten Pause setzt alles mit voller Kraft wieder ein; Größe 0…1.
        case drop(at: Double, size: Float)
        /// Bass fehlt länger, als der Groove es sonst tut. Erst eine Nachfrage beim Schlagzeug macht daraus einen Break.
        case suspectBreak(at: Double)
    }

    private let hop: Int
    private var n = 0
    private var low: Band, mid: Band, top: Band
    private var all = 0.0, power = 0.0
    private let allFall: Double
    private var onLow = Onset(floor: 0.14, share: 0.38), onMid = Onset(floor: 0.2, share: 0.5), onTop = Onset(floor: 0.22, share: 0.45)
    /// Gerade ausgelöster Klang: bekommt noch 10 ms, um seine volle Stärke zu zeigen.
    private var pending: [(hit: DanceHit, left: Int, top: Double)] = []
    private var lastLow = -99.0, lastMid = -99.0

    // Break und Drop
    private var norm = 1e-4, heard = 0.0
    private var gaps: [(at: Double, length: Double)] = []
    private var lastBass = -99.0, firstBass: Double?
    private(set) var resting = false
    private(set) var suspectedAt: Double?
    /// Taktraster aus der Analyse und wie sicher seine Eins ist: Ein Drop fällt auf eine Eins, nicht auf den Auftakt davor.
    var grid: BeatGrid?, oneSure: Float = 0
    /// Der Bass ist wieder da, aber noch ist offen, ob es der Drop ist: seit wann und wie lange er weg war.
    private var comeback: (at: Double, away: Double)?
    private var restedAt = 0.0
    /// Spitzen von Bass und Gesamtpegel im laufenden Groove – daran misst sich ein Drop nach einem Break.
    private var full = (low: 0.0, all: 0.0)
    /// Dieselben Spitzen je halbe Sekunde, die letzten neun Sekunden: Setzt nach einem Intro plötzlich alles ein, ist auch das ein Drop.
    private var past: [(low: Double, all: Double)] = [], blockEnd = 0.0, lastDrop = -99.0

    // Verlauf für Spannung und Charakter
    private var fast = 0.0, slow = 0.0, tension = 0.0
    private var hop20 = 0
    private var sums = (depth: 0.0, bright: 0.0, level: 0.0, square: 0.0, hits: 0.0, weight: 0.0)
    private(set) var character = DanceCharacter()
    private(set) var energy: DanceEnergy

    init(rate: Double, energy: DanceEnergy = DanceEnergy()) {
        self.energy = energy
        hop = max(1, Int((rate * 0.005).rounded()))
        func fall(_ s: Double) -> Double { exp(-1 / (s * rate)) }
        low = Band(f1: Biquad(35, high: true, rate: rate), f2: Biquad(110, high: false, rate: rate), f3: Biquad(110, high: false, rate: rate), fall: fall(0.05))
        mid = Band(f1: Biquad(300, high: true, rate: rate), f2: Biquad(300, high: true, rate: rate), f3: Biquad(3000, high: false, rate: rate), fall: fall(0.03))
        top = Band(f1: Biquad(6000, high: true, rate: rate), f2: Biquad(6000, high: true, rate: rate), f3: nil, fall: fall(0.02))
        allFall = fall(0.05)
    }

    /// Nächster Abtastwert, gespielt zum Zeitpunkt `at` (nur alle 5 ms gebraucht). `true`, wenn ein Schritt fertig ist:
    /// dann `step(at:)` aufrufen.
    mutating func push(_ x: Float) -> Bool {
        let v = Double(x)
        low.run(v); mid.run(v); top.run(v)
        all = max(abs(v), all * allFall); power += v * v
        n += 1
        guard n == hop else { return false }
        n = 0
        return true
    }

    /// Alle 5 ms: was ist gerade passiert? `level` kommt alle 20 ms.
    mutating func step(at t: Double) -> (events: [Event], level: DanceState.Level?) {
        var out: [Event] = []
        let a = onLow.step(low.env), b = onMid.step(mid.env), c = onTop.step(top.env)
        // Fertige Klänge melden
        for i in pending.indices {
            let r = pending[i].hit.kind == .kick ? a.rise : pending[i].hit.kind == .hat ? c.rise : b.rise
            pending[i].hit.strength = max(pending[i].hit.strength, Float(min(1, r))); pending[i].top = max(pending[i].top, c.rise); pending[i].left -= 1
        }
        while let p = pending.first, p.left <= 0 {
            var h = p.hit
            // Mitten und Höhen zugleich: Snare oder Klatschen. Nur Mitten: ein Ton der Melodie.
            if h.kind == .note, p.top > 0.3 { h.kind = .snare }
            pending.removeFirst()
            // Das Klicken der Kick selbst ist kein eigener Ton
            if h.kind == .note, abs(h.at - lastLow) < 0.03 { continue }
            out.append(.hit(h)); sums.hits += 1; energy.hits += 1
        }
        if a.hit { pending.append((DanceHit(kind: .kick, at: t, strength: Float(min(1, a.rise))), 2, c.rise)); lastLow = t }
        if b.hit { pending.append((DanceHit(kind: .note, at: t, strength: Float(min(1, b.rise))), 2, c.rise)); lastMid = t }
        if c.hit, t - lastMid > 0.03, t - lastLow > 0.03 { pending.append((DanceHit(kind: .hat, at: t, strength: Float(min(1, c.rise))), 2, c.rise)) }

        norm = max(all, norm * exp(-0.005 / 3), 1e-4)
        if all > 1e-3 { if let e = turn(t) { out.append(e) } }
        hop20 += 1
        guard hop20 == 4 else { return (out, nil) }
        hop20 = 0
        return (out, listen(t))
    }

    /// Bass weg oder wieder da? Maßstab ist die längste Pause des laufenden Grooves: Hip-Hop lässt mehr Luft als House.
    private mutating func turn(_ t: Double) -> Event? {
        heard += 0.005
        if let drop = land(t) { return drop }
        if !resting, comeback == nil, suspectedAt == nil, t - lastBass < 0.6 { full = (max(low.env, full.low * exp(-0.005 / 6)), max(all, full.all * exp(-0.005 / 6))) }
        // Anteil statt Pegel – leiser oder lauter gedreht zählt nicht
        if low.env / max(1e-6, all) > 0.33, all > 0.12 * norm {
            let gap = t - lastBass
            lastBass = t; suspectedAt = nil
            if firstBass == nil { firstBass = t }
            if comeback == nil, resting { comeback = (t, t - restedAt) }
            if gap > 0.12 { gaps.append((t, gap)) }
            gaps.removeAll { t - $0.at > 10 }
        } else if firstBass != nil, !resting, suspectedAt == nil {
            let usual = gaps.map(\.length).max() ?? 0.9
            if t - lastBass > max(0.6, min(4, usual * 1.35 + 0.15)) { suspectedAt = t; return .suspectBreak(at: t) }
        }
        return nil
    }

    /// Setzt gerade alles ein? Nach einem Break zählt es nur, wenn es so kräftig klingt wie davor, und erst auf der Eins:
    /// Auftakt, Fill und einzelne Töne davor lösen nichts aus, ein leiser neuer Teil beendet die Pause ohne Drop.
    private mutating func land(_ t: Double) -> Event? {
        if t >= blockEnd { past.append((0, 0)); blockEnd = t + 0.5; if past.count > 18 { past.removeFirst() } }
        past[past.count - 1] = (max(past[past.count - 1].low, low.env), max(past[past.count - 1].all, all))
        let beat = grid?.period ?? 0.5
        func drop(_ size: Double) -> Event {
            resting = false; suspectedAt = nil; comeback = nil; gaps = []; lastDrop = t
            return .drop(at: t, size: Float(min(1, size)))
        }
        // Sprung gegenüber den letzten Sekunden (das Neueste ausgenommen, dort beginnt er ja gerade)
        if !resting, past.count >= 14, t - lastDrop > 8, onBeat(t) {
            let old = past.suffix(12).dropLast(2), deep = old.map(\.low).max()!, most = old.map(\.all).max()!
            if low.env > 2.2 * deep, all > 1.4 * most, low.env > 0.2 * all { return drop(0.45 + 0.2 * log2(all / max(1e-3, most))) }
        }
        guard let c = comeback else { return nil }
        if t - lastBass > 2 * beat { comeback = nil; return nil }   // war nur ein einzelner Ton
        // Breaks dauern fast immer eine gerade Zahl von Takten: Ein Fill im letzten Takt muss deshalb schon alles übertreffen
        let bars = ((t - restedAt) / (beat * Double(grid?.meter ?? 4))).rounded()
        let least = bars > 2 && bars.truncatingRemainder(dividingBy: 2) == 1 ? 1.05 : 0.8
        if all > least * full.all, low.env > least * full.low, onBeat(t) { return drop(0.35 + c.away / 16) }
        if t - c.at > 6 * beat { resting = false; comeback = nil; gaps = [] }
        return nil
    }

    /// Liegt `t` auf der Eins – oder, solange sie nicht sicher ist, auf irgendeinem Schlag?
    private func onBeat(_ t: Double) -> Bool {
        guard let g = grid else { return true }
        let x = (t - g.origin) / g.period, k = (x + 0.1).rounded(.down)
        guard x - k < 0.35 else { return false }
        return oneSure < 0.8 || Int(k) % g.meter == 0
    }

    /// Antwort auf `suspectBreak`: Ist auch das Schlagzeug weg?
    mutating func confirmBreak(_ yes: Bool, at t: Double) -> Bool {
        guard suspectedAt != nil else { return false }   // Bass ist inzwischen wieder da
        suspectedAt = nil
        if yes { resting = true; restedAt = lastBass } else { gaps.append((t, min(3, t - lastBass))); lastBass = t }
        return yes
    }

    /// Spannung (Mitten und Höhen steigen, Bass fehlt) und Charakter fortschreiben.
    private mutating func listen(_ t: Double) -> DanceState.Level {
        let e = log2(1e-4 + top.env + mid.env)
        if slow == 0 { slow = e; fast = e }
        fast += (e - fast) * 0.02 / 0.7; slow += (e - slow) * 0.02 / 7
        // Im laufenden Groove gibt es keine Spannung, auch wenn zwischen zwei Kicks Luft ist
        let noBass = heard > 5 && (resting || suspectedAt != nil || firstBass == nil)
        let goal = noBass ? min(1, max(0, (fast - slow - 0.12) / 1.3)) : 0
        tension += (goal - tension) * (goal > tension ? 0.06 : 0.12)
        let share = min(1, low.env / max(1e-6, all)), air = min(1, 4 * top.env / max(1e-6, all)), loud = all / norm
        if all > 1e-3 {
            // Gleitendes Mittel über etwa 25 s: Der Stil folgt dem Song, zappelt aber nicht
            let keep = exp(-0.02 / 25)
            sums = (sums.depth * keep + share, sums.bright * keep + air, sums.level * keep + loud, sums.square * keep + loud * loud, sums.hits * keep, sums.weight * keep + 1)
            let w = sums.weight, mean = sums.level / w
            func unit(_ x: Double, _ lo: Double, _ hi: Double) -> Float { Float(min(1, max(0, (x - lo) / (hi - lo)))) }
            character.depth = unit(sums.depth / w, 0.1, 0.6); character.bright = unit(sums.bright / w, 0.05, 0.65)
            character.density = unit(sums.hits / (w * 0.02), 1, 9)
            character.punch = unit(max(0, sums.square / w - mean * mean).squareRoot() / max(1e-6, mean), 0.2, 1)
            character.known = Float(min(1, w * 0.02 / 8))
        }
        energy.step(power / Double(4 * hop), low: low.env, mid: mid.env, top: top.env); power = 0
        return .init(at: t, low: Float(min(1, onLow.level)), mid: Float(min(1, onMid.level)), all: Float(loud), tension: Float(tension), energy: Float(energy.value), ebb: Float(energy.ebb))
    }
}

/// Wie viel Kraft der laufende Abschnitt hat, gemessen am ganzen Song: Eine leise Strophe bleibt leise, solange sie dauert.
/// Maßstab ist die lauteste Stelle bisher; dazu zählt, wie voll es klingt (Bass, dichte Klänge) – das hängt nicht vom Pegel ab.
struct DanceEnergy: Sendable {
    private(set) var value: Double
    /// Der Song blendet gerade aus (0…1): Er wird immer leiser und ist schon weit unter seiner lautesten Stelle. Ein leiser Teil,
    /// der leise bleibt, zählt nicht.
    private(set) var ebb = 0.0
    private var near = 0.0, trail = 0.0
    /// Lauteste Stelle der laufenden und der letzten fünf Sekunden: Nur wer Sekunde für Sekunde leiser wird, blendet aus.
    /// Ein leiser Teil fällt einmal ab und schwankt dann.
    private var peak = -99.0, peaks: [Double] = [], block = 0.0, falling = 0.0
    /// Klänge seit dem letzten Schritt.
    var hits = 0.0
    private var level = 0.0, loudest = -99.0, heard = 0.0
    private var low = 0.0, mid = 0.0, top = 0.0, rate = 0.0, fullest = 0.6
    /// Klangbild (Bänder in dB zum Pegel) jetzt und an der lautesten Stelle; so lange klingt es schon wie dort, nur leiser.
    private var tint = SIMD3<Double>(repeating: 0), loudTint = SIMD3<Double>(repeating: 0), alike = 0.0

    init(from value: Double = 0.6) { self.value = value }

    /// Alle 20 ms: mittlere Leistung und Hüllkurven der Bänder.
    mutating func step(_ power: Double, low l: Double, mid m: Double, top t: Double) {
        let dt = 0.02; defer { hits = 0 }
        near += (power - near) * dt / 0.4
        let quick = 10 * log10(near + 1e-9)
        trail = heard < 1 ? quick : trail + (quick - trail) * dt / 2.5
        peak = max(peak, quick); block += dt
        if block >= 1 {
            peaks = peaks.suffix(4) + [peak]; peak = -99; block = 0
            falling = peaks.count < 5 ? 0 : min(1, max(0, zip(peaks, peaks.dropFirst()).map { $0 - $1 }.min()! - 0.5))
        }
        let gap = heard < 6 ? 0 : loudest - quick
        let fading = min(1, max(0, (gap - 8) / 16)) * min(1, max(0, (trail - quick) / 4)) * falling
        ebb += (fading - ebb) * dt / (fading > ebb ? 0.6 : 0.8)
        guard power > 1e-7 else { return }   // Stille sagt nichts über den Song
        heard += dt
        // Anfangs zählt das wenige Gehörte ganz, dann gleitet es
        func follow(_ x: inout Double, _ goal: Double, _ time: Double) { x += (goal - x) * dt / min(time, max(dt, heard)) }
        follow(&level, power, 1.5); follow(&low, l * l, 3); follow(&mid, m * m, 3); follow(&top, t * t, 3); follow(&rate, hits / dt, 4)
        func dB(_ x: Double) -> Double { 10 * log10(x + 1e-9) }
        let now = dB(level), all = dB(low + mid + top)
        tint = SIMD3(dB(low) - all, dB(mid) - all, dB(top) - all)

        let full = 0.5 * min(1, max(0, (tint.x + 14) / 12)) + 0.5 * min(1, rate / 6)
        fullest = max(full, fullest - fullest * dt / 180, 0.6)
        // Karger Anfang: Da kommt wahrscheinlich noch Lauteres
        let ahead = now + (2 + 8 * (1 - full)) * exp(-heard / 60)
        // In den ersten Sekunden wäre ein einzelner Schlag schon die lauteste Stelle
        loudest += (now - loudest) * (heard < 3 ? 1 : now > loudest ? dt : dt / 180)
        // Klingt es lange genau wie an der lautesten Stelle, nur leiser, wurde leiser gedreht: Maßstab nachziehen
        let below = loudest - now, off = tint - loudTint
        if below < 2 { loudTint += off * min(1, dt / min(4, heard)) }
        alike = below > 3 && max(abs(off.x), abs(off.y), abs(off.z)) < 2 ? alike + dt : 0
        if alike > 60 { loudest += (now - loudest) * dt / 8 }

        let close = min(1, max(0, 1 + (now - max(loudest, ahead)) / 13))
        let goal = 0.7 * close + 0.3 * min(1, full / fullest)
        value += (goal - value) * dt / (goal > value ? 0.8 : 1.2)
    }
}

/// Zählt mit: Welcher Schlag ist die Eins? Ein Fenster von zwölf Sekunden verrät das oft nicht (Kick auf 1 und 3 klingt gleich),
/// der ganze Song schon: Harmonie und Basston wechseln am Taktanfang, neue Teile beginnen dort, die Snare liegt daneben. Jeder
/// gehörte Schlag wird deshalb einmal vermessen und zählt für den Rest des Songs mit. Hält auch das Raster selbst fest: Was
/// mit Schlagzeug sicher war, wirft ein Break ohne Schlagzeug nicht um.
struct DanceCount: Sendable {
    private struct Beat { var chord: [Float], bass: [Float], bands: [Float], kick: Float, snare: Float }
    private var heard: [Int: Beat] = [:]
    /// Schlag Nummer `index` liegt bei `at`.
    private var index = 0, at = 0.0
    private(set) var grid: BeatGrid?
    /// Abweichendes Raster und wie viel dafür spricht; `trust`: wie viel für das jetzige.
    private var rival: BeatGrid?, doubt: Float = 0, trust: Float = 0
    /// Stimmen je Taktart und Taktanfänge laut Analyse je Schlagnummer.
    private var meters = [Float](repeating: 0, count: 8), bars: [Int: Float] = [:], windows: Float = 0
    /// Wie sicher die Eins stimmt (0…1).
    private(set) var sure: Float = 0

    /// Nächste Analyse. `drums`: wie präsent das Schlagzeug zuletzt war.
    mutating func listen(_ new: BeatGrid?, bars found: [Double], drums: Float, samples: [Float], start: Double, rate: Double) {
        // Ohne Schlagzeug liegt die Analyse oft einen halben Schlag daneben
        let w = 0.3 + min(1, drums)
        if let new { settle(new, weight: w) }
        guard var g = grid else { return }
        measure(samples, start: start, rate: rate, g)
        // Taktanfänge zählen nur, wenn die Analyse dieselben Schläge meint
        if let new, g.sameBeat(as: new), !found.isEmpty {
            // Sie überlappen sich stark und wiederholen denselben Irrtum, deshalb verblassen alte Stimmen
            windows = windows * 0.9 + w; bars = bars.mapValues { $0 * 0.9 }.filter { $0.value > 0.001 }
            for b in found { bars[number(b, g), default: 0] += w / Float(found.count) }
        }
        let p = odds(g.meter), old = Self.mod(number(g.origin, g), g.meter), best = p.indices.max { p[$0] < p[$1] }!
        // Umzählen nur, wenn eine andere Eins deutlich besser passt; die Schläge selbst bleiben, wo sie sind
        let turn = best != old && p[best] > 0.45 && p[best] > 1.6 * p[old]
        if turn {
            var d = best - old
            if d > g.meter / 2 { d -= g.meter } else if d < -(g.meter / 2) { d += g.meter }
            g.origin += Double(d) * g.period; grid = g
        }
        let even = 1 / Float(g.meter)
        sure = max(0, (p[turn ? best : old] - even) / (1 - even)) * min(1, trust / 0.9) * max(0, 1 - doubt / max(0.01, trust))   // spricht gerade etwas gegen das Raster, ist auch die Eins unsicher
    }

    private static func mod(_ a: Int, _ m: Int) -> Int { ((a % m) + m) % m }
    private func number(_ t: Double, _ g: BeatGrid) -> Int { index + Int(((t - at) / g.period).rounded()) }

    /// Raster fortführen und verfeinern – oder austauschen, wenn oft genug ein anderes gehört wurde.
    private mutating func settle(_ new: BeatGrid, weight w: Float) {
        guard let old = grid else { return begin(new, w) }
        guard old.sameBeat(as: new) else {
            doubt = rival?.sameBeat(as: new) == true ? doubt + w : w
            rival = new
            if doubt >= trust { begin(new, doubt) }
            return
        }
        trust = max(trust, min(trust + w, 3 * w)); rival = nil; doubt = 0
        meters[new.meter] += w
        index = number(new.origin, old); at = new.origin
        var g = old.adopting(new, keepOne: true)
        if let m = (3...7).max(by: { meters[$0] < meters[$1] }), meters[m] > 1.5 * meters[g.meter] + 0.5 { g.meter = m }
        grid = g
    }

    private mutating func begin(_ new: BeatGrid, _ w: Float) {
        self = DanceCount()
        grid = new; at = new.origin; trust = w; meters[new.meter] = w
        if new.meter == 2 { grid!.meter = 4 }   // zwei Schläge sind für den Tanz ein halber Vierer
    }

    /// Jeden Schlag einmal vermessen: Harmonie, Basston, Klangfarbe, Kick und Snare.
    private mutating func measure(_ x: [Float], start: Double, rate: Double, _ g: BeatGrid) {
        let step = max(1, Int(rate / 6000)), slow = rate / Double(step), n = x.count / step
        // Heruntergerechnet für Tonhöhen; Energie gesamt, tief (Kick) und hoch (Snare)
        var tone = [Float](repeating: 0, count: n), all = tone, deep = tone, high = tone
        let k = Float(1 - exp(-2 * Double.pi * 120 / slow)); var y: Float = 0
        for i in 0..<n {
            var a: Float = 0, d: Float = 0
            for j in i * step..<(i + 1) * step { a += x[j]; let q = x[j] - x[max(0, j - 1)]; d += q * q }
            a /= Float(step); y += (a - y) * k
            tone[i] = a; all[i] = a * a; deep[i] = y * y; high[i] = d / Float(step)
        }
        func mean(_ v: [Float], _ from: Double, _ to: Double) -> Float {
            let a = max(0, Int(from * slow)), b = min(n, Int(to * slow))
            return b > a ? v[a..<b].reduce(0, +) / Float(b - a) : 0
        }
        func rise(_ v: [Float], _ t: Double) -> Float {
            let a = mean(v, t - 0.09, t - 0.015), b = mean(v, t - 0.015, t + 0.07)
            return max(0, b - a) / (a + b + mean(v, t - 0.4, t + 0.4) + 1e-9)
        }
        func unit(_ v: [Float]) -> [Float] { let l = v.reduce(0, +); return l > 1e-6 ? v.map { ($0 / l).squareRoot() } : v }
        let length = Double(n) / slow
        for b in Int(((start + 0.1 - g.origin) / g.period).rounded(.up))... {
            let t = g.origin + Double(b) * g.period - start, i = number(t + start, g)
            if t + g.period > length { break }
            if heard[i] != nil { continue }
            let from = Int(t * slow), m = min(n - from, Int(g.period * slow))
            // Stärke eines Halbtons (Goertzel mit weichem Fenster)
            func note(_ q: Int) -> Float {
                let c = Float(2 * cos(2 * Double.pi * 440 * pow(2, Double(q - 69) / 12) / slow)); var s1: Float = 0, s2: Float = 0
                for j in 0..<m { let u = Float(j) / Float(m); (s1, s2) = (tone[from + j] * 4 * u * (1 - u) + c * s1 - s2, s1) }
                return max(0, s1 * s1 + s2 * s2 - c * s1 * s2).squareRoot() / Float(m)
            }
            var chord = [Float](repeating: 0, count: 12)
            for q in 50..<86 { chord[q % 12] += note(q) }
            heard[i] = Beat(chord: unit(chord), bass: unit((28..<50).map(note)), bands: [deep, all, high].map { log2(mean($0, t, t + g.period) + 1e-9) },
                            kick: rise(deep, t), snare: rise(high, t))
        }
        if heard.count > 600, let last = heard.keys.max() { heard = heard.filter { $0.key > last - 500 } }
    }

    /// Was für jeden Schlag des Taktes als Eins spricht.
    func signs(_ m: Int) -> [[Float]] {
        // Wechsel an Schlag i: die nächsten `w` Schläge gegen die letzten `w`
        func change(_ i: Int, _ w: Int, _ v: (Beat) -> [Float]) -> Float? {
            let a = (i - w..<i).compactMap { heard[$0] }, b = (i..<i + w).compactMap { heard[$0] }
            guard a.count == w, b.count == w else { return nil }
            var sum: Float = 0
            for j in v(a[0]).indices { let d = b.reduce(Float(0)) { $0 + v($1)[j] } - a.reduce(Float(0)) { $0 + v($1)[j] }; sum += d * d }
            return sum.squareRoot() / Float(w)
        }
        /// Mittel je Zählzeit, verglichen mit dem Durchschnitt des Songs.
        func compare(_ floor: Float, _ v: (Int) -> Float?) -> [Float] {
            var sum = [Float](repeating: 0, count: m), n = sum
            for i in heard.keys { if let x = v(i) { let p = Self.mod(i, m); sum[p] += x; n[p] += 1 } }
            let all = sum.reduce(0, +) / max(1, n.reduce(0, +))
            return sum.indices.map { n[$0] > 0 ? (sum[$0] / n[$0] - all) / (all + floor) * n[$0] / (n[$0] + 2) : 0 }
        }
        var vote = [Float](repeating: 0, count: m), part = vote
        for (i, v) in bars { vote[Self.mod(i, m)] += v / (windows + 1) }
        // Neuer Teil: Wo sich der Klang für zwei Takte ändert (nicht nur für eine kurze Pause der Melodie), und zwar schlagartig
        var jump: [Int: Float] = [:]
        for i in heard.keys { if let long = change(i, 2 * m, { $0.bands }), long > 1.2, let short = change(i, 2, { $0.bands }) { jump[i] = long + 0.5 * short } }
        for (i, v) in jump where heard[i + 2 * m + 1] != nil && (1..<2 * m).allSatisfy({ (jump[i - $0] ?? 0) < v && (jump[i + $0] ?? 0) <= v }) { part[Self.mod(i, m)] += min(1.5, v / 3) }
        part = part.map { $0 / (1 + $0) }
        let kick = compare(0.05) { heard[$0]!.kick }, snare = compare(0.05) { heard[$0]!.snare }
        let back = (0..<m).map { p in m == 4 ? (snare[(p + 1) % 4] + snare[(p + 3) % 4] - snare[p] - snare[(p + 2) % 4]) / 2 : -snare[p] }
        return [vote, compare(0.05) { change($0, 2) { $0.chord } }, compare(0.05) { change($0, m) { $0.chord } },
                compare(0.05) { change($0, 2) { $0.bass } }, compare(0.05) { change($0, m) { $0.bass } }, part, kick, back]
    }

    private static let weights: [Float] = [2.7, 0.65, 0.35, 0.7, 0.4, 1.5, 0.7, 0.65]

    /// Wahrscheinlichkeit jeder Zählzeit, die Eins zu sein.
    private func odds(_ m: Int) -> [Float] {
        let s = signs(m), e = (0..<m).map { p in exp(zip(Self.weights, s).reduce(Float(0)) { $0 + $1.0 * $1.1[p] }) }, all = e.reduce(0, +)
        return e.map { $0 / all }
    }
}
