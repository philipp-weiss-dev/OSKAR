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
        /// Bass kommt nach einer echten Pause zurück; Größe 0…1.
        case drop(at: Double, size: Float)
        /// Bass fehlt länger, als der Groove es sonst tut. Erst eine Nachfrage beim Schlagzeug macht daraus einen Break.
        case suspectBreak(at: Double)
    }

    private let hop: Int
    private var n = 0
    private var low: Band, mid: Band, top: Band
    private var all = 0.0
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

    // Verlauf für Spannung und Charakter
    private var fast = 0.0, slow = 0.0, tension = 0.0
    private var hop20 = 0
    private var sums = (depth: 0.0, bright: 0.0, level: 0.0, square: 0.0, hits: 0.0, weight: 0.0)
    private(set) var character = DanceCharacter()

    init(rate: Double) {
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
        all = max(abs(v), all * allFall)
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
            out.append(.hit(h)); sums.hits += 1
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
        // Anteil statt Pegel – leiser oder lauter gedreht zählt nicht
        if low.env / max(1e-6, all) > 0.33, all > 0.12 * norm {
            let gap = t - lastBass, first = firstBass == nil
            lastBass = t; suspectedAt = nil
            if first { firstBass = t }
            if first || resting {
                let away = first ? heard : gap
                resting = false; gaps = []
                return away > 3 ? .drop(at: t, size: Float(min(1, 0.35 + away / 16))) : nil
            }
            if gap > 0.12 { gaps.append((t, gap)) }
            gaps.removeAll { t - $0.at > 10 }
        } else if firstBass != nil, !resting, suspectedAt == nil {
            let usual = gaps.map(\.length).max() ?? 0.9
            if t - lastBass > max(0.6, min(4, usual * 1.35 + 0.15)) { suspectedAt = t; return .suspectBreak(at: t) }
        }
        return nil
    }

    /// Antwort auf `suspectBreak`: Ist auch das Schlagzeug weg?
    mutating func confirmBreak(_ yes: Bool, at t: Double) -> Bool {
        guard suspectedAt != nil else { return false }   // Bass ist inzwischen wieder da
        suspectedAt = nil
        if yes { resting = true } else { gaps.append((t, min(3, t - lastBass))); lastBass = t }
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
        return .init(at: t, low: Float(min(1, onLow.level)), mid: Float(min(1, onMid.level)), all: Float(loud), tension: Float(tension))
    }
}
