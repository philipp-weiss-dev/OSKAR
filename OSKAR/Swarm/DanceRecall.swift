import Accelerate
import Foundation
import simd

/// Ein Abschnitt des laufenden Songs (Strophe, Refrain, Break …), live am Klang erkannt.
struct DanceSection: Sendable, Equatable {
    /// Gleiche Nummer: Derselbe Teil kehrt wieder. Nummern werden nie neu vergeben, auch nicht im nächsten Song.
    var id: Int
    /// Zum wievielten Mal er zu hören ist (1 = zum ersten Mal) und wie sicher das ist (0…1).
    var occurrence: Int
    var confidence: Float
    /// Wann er begonnen hat.
    var since: Double

    /// So viel größer wird er getanzt: beim zweiten Mal 7 %, ab dem dritten 13 %.
    var growth: Float { occurrence < 2 ? 1 : occurrence == 2 ? 1.07 : 1.13 }
}

/// Merkt sich den laufenden Song und erkennt, wenn ein Teil wiederkehrt oder ein neuer beginnt.
///
/// Jeder halbe Schlag bekommt einen Fingerabdruck: welche Töne klingen, wie sich der Klang auf die Höhenlagen verteilt und was
/// darin zuerst kommt – alles als Anteil, die Lautstärke zählt nicht. Kehrt ein Teil wieder, gleichen die letzten Takte einer
/// früheren Stelle deutlich mehr als dem, was gerade noch lief. Dieser Abstand entscheidet, nicht die Ähnlichkeit allein: Ein
/// Song, der überall gleich klingt, hat keine Abschnitte. Im Zweifel meldet er nichts. Nichts davon wird gespeichert.
struct DanceRecall {
    private struct Look { var at: Double; var tones: SIMD16<Float>, bands: SIMD16<Float> }
    private struct Step { var at: Double; var tones: SIMD16<Float>, bands: SIMD16<Float>, order: SIMD16<Float> }
    private struct Part { var from: Int, id: Int, occurrence: Int }

    private(set) var section: DanceSection?

    // Klang: alle 20 ms ein Blick auf die letzten 4096 Werte, 30 Sekunden lang aufgehoben
    private static let size = 4096
    private let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private let rate: Double, hop: Int
    private let tone: [Int], band: [Int]
    private var ring = [Float](repeating: 0, count: size), pos = 0, left: Int
    private var work = [Float](repeating: 0, count: size), re = [Float](repeating: 0, count: size / 2), im = [Float](repeating: 0, count: size / 2)
    private var looks: [Look] = []

    // Halbe Schläge
    private var steps: [Step] = []
    private var pulse: BeatGrid?, seen: BeatGrid?, cut: Double?
    /// Tempo, das nicht zum bisherigen passt – gilt erst, wenn es eine Weile dabei bleibt.
    private var odd: (period: Double, since: Double)?

    // Abschnitte
    private var parts: [Part] = [], number = 0
    /// Ähnlichkeit der letzten 16 Schritte mit allen früheren.
    private var rows: [[Float]] = []
    /// Je Schritt des laufenden Teils: wie gut er sich selbst wiederholt und wie neu er klingt (dB, über zwei Takte und über einen).
    private var known: [Float] = [], news: [Float] = [], quick: [Float] = []
    /// Vermutete Grenze, die gleich gilt, und eine, die erst gilt, wenn das Neue auch bleibt.
    private var due: (at: Int, wait: Int, sure: Float)?, hold: (at: Int, sure: Float)?
    /// So ähnlich war der laufende Teil schon bei seinem Beginn einem früheren.
    private var rival: Float = 0

    init(rate: Double) {
        self.rate = rate
        hop = Int(rate * 0.02); left = hop
        let edges = [45.0, 90, 180, 360, 720, 1440, 2880, 5760, 11500, 20000], f = (0..<Self.size / 2).map { Double($0) * rate / Double(Self.size) }
        tone = f.map { $0 > 170 && $0 < 2100 ? ((Int((12 * log2($0 / 440)).rounded()) % 12) + 12) % 12 : -1 }
        band = f.map { f in (edges.firstIndex { f < $0 } ?? 0) - 1 }
    }

    /// Neuer Song: alles vergessen.
    mutating func forget() {
        pause(); section = nil; pulse = nil; odd = nil
        steps = []; parts = []; rows = []; mark()
    }

    /// Kurz unterbrochen: Der Song bleibt bekannt, nur die Zeit läuft neu.
    mutating func pause() { looks = []; cut = nil; seen = nil }

    /// Vom Audio-Thread. `end`: wann der letzte Wert gespielt wird.
    mutating func hear(_ p: UnsafeBufferPointer<Float>, endsAt end: Double, grid: BeatGrid?) {
        if let l = looks.last, end - l.at > 2 { pause() }   // Lücke (Ruhezustand): nicht mit Leere auffüllen
        for (i, v) in p.enumerated() {
            ring[pos] = v
            pos += 1; if pos == Self.size { pos = 0 }
            left -= 1
            guard left == 0 else { continue }
            left = hop
            look(at: end - Double(p.count - 1 - i + Self.size / 2) / rate)
            if let grid { walk(grid) }
        }
    }

    // MARK: - Fingerabdruck

    private mutating func look(at t: Double) {
        let n = Self.size, half = n / 2, a = n - pos
        var c = SIMD16<Float>(repeating: 0), b = c
        work.withUnsafeMutableBufferPointer { w in re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
            ring.withUnsafeBufferPointer { x in
                w.baseAddress!.update(from: x.baseAddress! + pos, count: a)
                (w.baseAddress! + a).update(from: x.baseAddress!, count: pos)
            }
            vDSP_vmul(w.baseAddress!, 1, window, 1, w.baseAddress!, 1, vDSP_Length(n))
            var z = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!)
            w.withMemoryRebound(to: DSPComplex.self) { vDSP_ctoz($0.baseAddress!, 2, &z, 1, vDSP_Length(half)) }
            fft.forward(input: z, output: &z)
            for i in 3..<half {
                let v = r[i] * r[i] + m[i] * m[i]
                if tone[i] >= 0 { c[tone[i]] += v.squareRoot() }
                if band[i] >= 0 { b[band[i]] += v }
            }
        } } }
        looks.append(Look(at: t, tones: c, bands: b))
        if looks.count > 1600 { looks.removeFirst(100) }
    }

    /// Nächste halbe Schläge abschneiden, sobald sie ganz gehört sind.
    private mutating func walk(_ grid: BeatGrid) {
        guard let now = looks.last?.at, let first = looks.first?.at else { return }
        if grid != seen { seen = grid; tune(grid, now) }
        guard let g = pulse else { return }
        if cut == nil { cut = g.origin + ((first - g.origin) / g.period).rounded(.up) * g.period }
        while let a = cut {
            let b = g.origin + ((a - g.origin) / g.period + 1).rounded() * g.period
            guard b <= now else { return }
            cut = b
            var c = SIMD16<Float>(repeating: 0), e = c, r = c
            for l in looks.reversed() {
                if l.at < a { break }
                guard l.at < b else { continue }
                c += l.tones; e += l.bands
                // Zwei Hälften je Schritt: Tiefen, Mitten, Höhen
                let k = l.at < (a + b) / 2 ? 0 : 1
                r[k] += l.bands[0] + l.bands[1]
                r[2 + k] += l.bands[2] + l.bands[3] + l.bands[4] + l.bands[5]
                r[4 + k] += l.bands[6] + l.bands[7] + l.bands[8]
            }
            let total = max(1e-9, e.sum())
            for i in 0..<9 { e[i] = 10 * max(-4, log10(e[i] / total + 1e-9)) }
            for i in 0..<3 { let s = max(1e-9, r[2 * i] + r[2 * i + 1]); r[2 * i] = (r[2 * i] / s).squareRoot(); r[2 * i + 1] = (r[2 * i + 1] / s).squareRoot() }
            let mean = c.sum() / 12
            for i in 0..<12 { c[i] -= mean }
            steps.append(Step(at: a, tones: c / max(1e-9, (c * c).sum().squareRoot()), bands: e, order: r))
            weigh()
        }
    }

    /// Raster übernehmen. Ohne Schlagzeug findet die Analyse oft das halbe, doppelte oder ein ganz falsches Tempo – das zählt nicht.
    private mutating func tune(_ g: BeatGrid, _ now: Double) {
        var t = g.period
        while t > 0.4 { t /= 2 }
        while t < 0.2 { t *= 2 }
        guard let p = pulse else { pulse = BeatGrid(origin: g.origin, period: t, meter: 1); return }
        func same(_ a: Double, _ b: Double) -> Bool { abs(a / b - 1) < 0.03 }
        for k in [0.5, 2] where same(t * k, p.period) { t *= k }
        let new = BeatGrid(origin: g.origin, period: t, meter: 1)
        if same(t, p.period) { pulse = new; odd = nil; return }
        guard let o = odd, same(t, o.period) else { odd = (t, now); return }
        guard now - o.since > 9 else { return }
        // Das neue Tempo stimmt: die letzten 30 Sekunden neu einteilen
        odd = nil; pulse = new; cut = nil
        steps.removeAll { $0.at >= looks[0].at }
        while parts.count > 1, parts.last!.from >= steps.count { parts.removeLast() }
        rows = []; mark()
    }

    // MARK: - Vergleichen

    private static func same(_ a: Step, _ b: Step) -> Float {
        let d = a.bands - b.bands
        return 0.45 * max(0, (a.tones * b.tones).sum()) + 0.4 / (1 + (d * d).sum() / 9 / 6.25) + 0.15 * max(0, (a.order * b.order).sum() * 5 / 3 - 4)
    }

    /// Wie ähnlich die letzten `w` Schritte denen sind, die bei `p` enden (0…1).
    private func match(_ p: Int, _ w: Int) -> Float {
        var s: Float = 0
        for k in 0..<w { s += rows[rows.count - 1 - k][p - k] }
        return s / Float(w)
    }

    /// Ähnlichste Stelle in Teil `k`; `end`: so weit reicht der laufende, `lead`: um so viel darf sie vor seinem Anfang beginnen.
    private func best(_ k: Int, _ w: Int, end: Int, lead: Int = 0) -> Float {
        let from = max(w - 1, parts[k].from + w - 1 - lead), to = k + 1 < parts.count ? parts[k + 1].from : end
        return from < to ? (from..<to).reduce(0) { max($0, match($1, w)) } : 0
    }

    /// Wie anders die letzten `w` Schritte klingen als jede Stelle davor in diesem Teil (dB).
    private func novelty(_ w: Int, from: Int) -> Float {
        let n = steps.count
        guard n - from >= 2 * w else { return 0 }
        var last = SIMD16<Float>(repeating: 0), old = last, least = Float.infinity
        for i in 0..<w { last += steps[n - 1 - i].bands; old += steps[from + i].bands }
        for p in from...(n - 2 * w) {
            let d = (last - old) / Float(w)
            least = min(least, (d * d).sum() / 9)
            old += steps[p + w].bands - steps[p].bands
        }
        return least.squareRoot()
    }

    /// Schärfster Wechsel des Klangs im Umkreis eines Takts: dort liegt die Grenze.
    private func edge(_ near: Int) -> Int {
        func jump(_ c: Int) -> Float {
            var d = SIMD16<Float>(repeating: 0)
            for i in 0..<8 { d += steps[c + i].bands - steps[c - 1 - i].bands }
            return (d * d).sum()
        }
        return (max(8, near - 8)...min(steps.count - 8, near + 8)).max { jump($0) < jump($1) } ?? near
    }

    private mutating func weigh() {
        if steps.count > 3000 { steps.removeFirst(steps.count - 1); parts = []; rows = [] }   // stundenlanger Mix: neu anfangen
        let n = steps.count - 1
        rows.append(steps.map { Self.same(steps[n], $0) })
        if rows.count > 16 { rows.removeFirst() }
        if parts.isEmpty { number += 1; parts = [Part(from: 0, id: number, occurrence: 1)]; mark(); tell(0) }
        guard rows.count == 16 else { return }
        if comeBack(n) { return }
        breakAway(n)
    }

    /// Kehrt ein früherer Teil wieder? Nach einem Takt, wenn es eindeutig ist, sonst nach zweien.
    private mutating func comeBack(_ n: Int) -> Bool {
        let cur = parts.last!
        for (w, gap) in [(8, Float(0.16)), (12, 0.136), (16, 0.12)] where parts.count > 1 && n - w >= cur.from - 1 {
            var own = rival, old: (Float, Int) = (0, 0)
            for (k, q) in parts.enumerated() {
                if q.id == cur.id { own = max(own, best(k, w, end: n - 4, lead: w - 1)); continue }
                // Gleich wieder in den vorigen Teil zurück geht es nur, wenn es ganz sicher ist
                let hasty = k == parts.count - 2 && n - w + 1 - cur.from < 40
                if hasty, w < 16 { continue }
                let m = best(k, w, end: n, lead: 2)
                if m > old.0, !hasty || m > 0.9 { old = (m, k) }
            }
            guard old.0 > 0.72, old.0 - own > gap else { continue }
            enter(parts[old.1].id, at: max(n - w + 1, cur.from + 1), min(1, (old.0 - 0.7) * 5) * min(1, (old.0 - own) * 4))
            return true
        }
        return false
    }

    /// Beginnt etwas Neues? Dann klingt es zwei Takte lang (bei sehr großem Unterschied einen) anders als alles in diesem Teil.
    private mutating func breakAway(_ n: Int) {
        let from = parts.last!.from, k = parts.count - 1
        func long(_ steps: Int) -> Bool { steps >= 44 && Double(steps) * (pulse?.period ?? 0.25) > 11.5 }
        known.append(n - from >= 16 ? best(k, 8, end: n - 3) : 0)
        news.append(novelty(16, from: from)); quick.append(novelty(8, from: from))

        if let d = due {
            due!.wait -= 1
            guard d.wait <= 0 else { return }
            // Läuft es gerade auf einer früheren Spur, noch kurz warten: Dann ist es wohl eine Rückkehr
            let old = parts.indices.reduce(Float(0)) { parts[$1].id == parts[k].id ? $0 : max($0, best($1, 8, end: d.at)) }
            if old > 0.8, d.wait > -10 { return }
            due = nil
            let own = parts.indices.reduce(Float(0)) { parts[$1].id == parts[k].id ? max($0, best($1, 16, end: d.at - 8)) : $0 }
            if own < 0.9 {
                // Was dazwischen lag und auch schon neu war, bekommt nachträglich seinen Platz
                if let h = hold, long(d.at - h.at) { number += 1; parts.append(Part(from: h.at, id: number, occurrence: 1)) }
                number += 1; enter(number, at: d.at, d.sure); rival = old; return
            }
        }
        if let h = hold {
            // Kommt das Vorige bald wieder, war es nur eine Hälfte der Schleife
            let back = (max(7, from)..<h.at).reduce(Float(0)) { max($0, match($1, 8)) }
            if n - h.at > 72 || back > 0.85 && long(n - h.at - 8) { number += 1; enter(number, at: h.at, h.sure); return }
            if n - h.at > 12, back > 0.85 { hold = nil }
        }

        let i = news.count - 2
        guard i > 24 else { return }
        // Was sich ohnehin ständig ändert, braucht mehr, um als neuer Teil zu gelten
        let steady = known[(i - 23)..<(i - 15)].reduce(0, +) / 8, need = max(1, 1 + 1.5 * (0.9 - steady))
        let big = steady > 0.88 && quick[i] > 6 && quick[i] >= quick[i - 1] && quick[i + 1] <= quick[i]
        guard big || news[i] > need && news[i] >= news[i - 1] && news[i + 1] < news[i] else { return }
        let at = edge(n - (big ? 8 : 16)), sure = min(1, (big ? quick[i] : news[i]) / need / 2)
        guard at - from >= 24 else { return }
        if long(at - from) { due = (at, 2, sure) } else if hold == nil { hold = (at, sure) }
    }

    private mutating func enter(_ id: Int, at b: Int, _ sure: Float) {
        // Ein kurzes Zwischenspiel oder ein zu früh als neu gemeldeter Teil zählt nicht als eigener
        if parts.count > 1, b - parts.last!.from < 32, parts[parts.count - 2].id == id || parts.last!.occurrence == 1 {
            let old = parts.removeLast()
            if parts.last!.id != id { parts.append(Part(from: old.from, id: id, occurrence: 1 + parts.count { $0.id == id })) }
        } else { parts.append(Part(from: b, id: id, occurrence: 1 + parts.count { $0.id == id })) }
        mark(); tell(sure)
    }

    private mutating func mark() { known = []; news = []; quick = []; due = nil; hold = nil; rival = 0 }
    private mutating func tell(_ sure: Float) {
        let p = parts.last!
        section = DanceSection(id: p.id, occurrence: p.occurrence, confidence: sure, since: steps[p.from].at)
    }
}
