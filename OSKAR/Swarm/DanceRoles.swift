import Foundation
import simd

/// Wer im Schwarm führt, wer begleitet und wie einig sich alle sind.
///
/// Alles sind weiche Felder im Raum, keine festen Punktgruppen: Wer gerade in einer Gegend des Körpers ist, macht deren Bewegung mit.
/// Nachbarn bewegen sich dadurch immer fast gleich, und der Schwarm bleibt ein Wesen mit Körperteilen, egal wie er sich windet.
/// Jede Geste ist eine Schleife statt eines Hin und Hers – so kehrt kein Punkt auf der Stelle um.
struct DanceRoles: Sendable {
    /// Stimmen, denen ein Körperteil zuhören kann.
    enum Voice: Int, CaseIterable, Sendable { case bass, drums, vocals, melody }
    /// Kanon: dieselbe Bewegung läuft versetzt durch den Körper. Ruf und Antwort: zwei Hälften wechseln sich taktweise ab.
    /// Solo: Ein Teil greift weit aus, der Rest wird still. Gemeinsam: alle zugleich, nur an Höhepunkten.
    enum Form: Int, CaseIterable, Sendable { case canon, call, solo, unison }

    private(set) var voice: Voice?
    private(set) var form = Form.solo
    /// Wie abgesetzt getanzt wird (0 = gleichmäßig … 1 = auf jedem Schlag ankommen), gibt `DanceShow` vor.
    var crisp: Float = 0
    /// Wie einig sich der Schwarm ist (0 = jeder treibt für sich … 1 = alle in dieselbe Richtung).
    private(set) var order: Float = 0.1
    /// So ruhig begleitet der Rest (1 = normal).
    private(set) var calm: Float = 1
    /// Gemeinsamer Weg aller, die schon mitmachen – auch der Lichtkern geht ihn mit.
    private(set) var carry = SIMD3<Float>(repeating: 0)

    /// Wie deutlich jede Stimme zu hören ist, und Klänge je Sekunde (Kick, Snare und Hi-Hat, Töne).
    private var heard = SIMD4<Float>(repeating: 0), rate = SIMD3<Float>(repeating: 0), loud: Float = 0.5
    /// Gewichte der führenden Stimmen und der Formen: gleiten, nie geschaltet.
    private var lead = SIMD4<Float>(repeating: 0), share = SIMD4<Float>(repeating: 0)
    /// Kontrapunkt: Der Körper tanzt halb so schnell, während das Schlagzeug rennt.
    private var half: Float = 0, counter = false
    /// In einer Figur sind alle Wege kürzer; der Wechsel gleitet.
    private var reach: Float = 1
    private var phrase = Int.min, since = 0.0, held = 0, turns: UInt64 = 0, rested = false, lastDrop: Float = 99
    /// Zwei Takte als Umlauf (0…1), ihre Länge in Schlägen und langsames Wandern der Körperteile.
    private var run: Float = 0, span: Float = 8, drift: Float = 0
    /// Wie lange er den Song schon tanzt (0…1).
    private var warm: Float = 0, song: UInt64 = 0

    // Für dieses Bild
    /// Je Stimme eine Spalte, damit jeder Punkt alle vier in einem Zug berechnet.
    private var poles = simd_float4x3()
    /// Ansatz und Spitze des führenden Körperteils: Die Spitze kommt später und schwingt nach.
    private var root = simd_float4x3(), tip = simd_float4x3()
    private var row = SIMD3<Float>(0, 1, 0), pole = SIMD3<Float>(0, 1, 0)
    private var parts = (SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 0))
    private var swoop = SIMD3<Float>(repeating: 0), loose: Float = 0

    /// `now`: Schläge ab einer Takt-Eins; `beats`: dieselbe Zeit ohne Sprünge. `still`: So sehr hält er gerade inne. `figure`: Eine Figur soll lesbar bleiben.
    mutating func step(_ dt: Float, _ d: DanceFrame?, new hits: [DanceHit], now: Double, beats: Double, meter: Double, hz: Float, moves: SignatureMoves, side: Float, gather: Float, still: Float, figure: Bool) {
        func follow(_ x: inout Float, _ goal: Float, _ rate: Float) { x += (goal - x) * (1 - exp(-dt * rate)) }
        if moves.mix != song { song = moves.mix; warm = 0 }
        warm = min(1, warm + dt * hz / Float(16 * meter))
        listen(dt, d, hits)
        decide(d, now: now, beats: beats, meter: meter, moves: moves)

        // Umgewichten dauert etwa zwei Schläge, nach einem Drop einen
        let blend = 1 - exp(-dt * hz * (lastDrop < 1 ? 1.4 : 0.7))
        for v in Voice.allCases { let i = v.rawValue; lead[i] += ((v == voice ? 0.35 + 0.65 * heard[i] : 0) - lead[i]) * blend }
        for f in Form.allCases { share[f.rawValue] += ((f == form && voice != nil ? 1 : 0) - share[f.rawValue]) * blend }
        follow(&half, counter ? 1 : 0, 0.8 * hz)
        agree(dt, d, meter: meter, hz: hz, gather: gather)
        follow(&calm, (1 - 0.24 * share[Form.solo.rawValue]) * (1 - 0.2 * half), 1.2)

        follow(&reach, figure ? 0.35 : 1, 1.5)
        let aim = Float((now / (2 * meter)).truncatingRemainder(dividingBy: 1))
        var late = aim - run; late -= late.rounded()
        run = (run + dt * hz / Float(2 * meter) * max(0.6, min(1.4, 1 + late * 4))).truncatingRemainder(dividingBy: 1)
        drift = (drift + dt * 0.9 * (1 - 0.8 * still)).truncatingRemainder(dividingBy: 200 * .pi)
        follow(&span, Float(2 * meter), 1)
        pose(dt, beats, hz: hz, side: side, scale: reach * (1 - 0.9 * still))
    }

    private mutating func listen(_ dt: Float, _ d: DanceFrame?, _ hits: [DanceHit]) {
        rate *= exp(-dt / 3)
        for h in hits { switch h.kind { case .kick: rate.x += 1 / 3; case .snare, .hat: rate.y += 1 / 3; case .note: rate.z += 1 / 3 } }
        // Im Break gibt es weder Bass noch Schlagzeug, auch wenn die Erkennung noch nachhängt
        let on: Float = d?.resting == true ? 0 : 1
        let goal = d.map { SIMD4<Float>(on * min(1, $0.bass * 1.4), on * min(1, 0.6 * $0.drums + 0.1 * (rate.x + rate.y)),
                                        min(1, $0.vocals * 1.4), min(1, rate.z / 3 + 0.25 * $0.mid)) } ?? .zero
        heard += (goal - heard) * (1 - exp(-dt * 1.2))
        loud += ((d?.loud ?? 0) - loud) * (1 - exp(-dt * 0.8))
    }

    /// Alle vier Takte: Wem hört er jetzt zu, und in welcher Form tanzen die Teile zusammen? Drop und Break entscheiden sofort neu.
    private mutating func decide(_ d: DanceFrame?, now: Double, beats: Double, meter: Double, moves: SignatureMoves) {
        guard let d else { return }
        let age = d.dropAge ?? 99, drop = age < 0.4 && age < lastDrop - 0.4
        lastDrop = age
        let turned = d.resting != rested; rested = d.resting
        let part = Int((now / (meter * 4)).rounded(.down)), next = part != phrase && beats - since > meter * 2
        let gone = age > 3 && (voice.map { heard[$0.rawValue] < 0.12 } ?? true)
        guard drop || turned || next || (gone && beats - since > meter && heard.max() > 0.2) else { return }
        phrase = part; since = beats; turns &+= 1
        func chance(_ salt: UInt64) -> Float { let z = (moves.mix &+ turns &* 31 &+ salt) &* 0x9E37_79B9_7F4A_7C15; return Float((z ^ (z >> 29)) >> 44) / Float(1 << 20) }

        // Die deutlichste Stimme führt, nach einer oder zwei Phrasen lieber eine andere
        var best: Voice?, most: Float = 0
        for v in Voice.allCases {
            let h = heard[v.rawValue]
            let score = h * (v == .vocals ? 1.25 : 1) - (v == voice ? [0.1, 0.4, 0.8][min(2, held)] : 0) + 0.22 * chance(UInt64(v.rawValue) + 1)
            if h > 0.18, best == nil || score > most { best = v; most = score }
        }
        held = best == voice ? held + 1 : 0
        // Beim Drop machen immer alle zugleich mit, auch wenn Bass und Schlagzeug gerade erst wieder zu hören sind
        if drop { voice = best ?? .drums; form = .unison; counter = false; return }
        voice = best
        guard let voice else { return }

        let sung = voice == .vocals || voice == .melody, full = fullness(d)
        func fit(_ f: Form) -> Float {
            let base: Float = switch f {
            case .canon: 0.45 + (sung ? 0.25 : 0) + 0.2 * full
            case .call: 0.2 + (sung ? 0 : 0.25) + 0.3 * full
            case .solo: 0.95 - 0.75 * full + (voice == .vocals ? 0.2 : 0)
            case .unison: full > 0.8 ? 0.55 : -1
            }
            return base - (f == form ? 0.45 : 0) + 0.3 * chance(UInt64(f.rawValue) + 11)
        }
        form = Form.allCases.max { fit($0) < fit($1) } ?? .canon
        counter = voice == .drums && form != .unison && full < 0.6 && rate.x + rate.y > 3.5 && chance(21) < 0.2
    }

    /// Wie voll die Musik gerade ist (0…1).
    private func fullness(_ d: DanceFrame) -> Float {
        // Erst zusammen machen sie einen Refrain: Viele Intros klingen für sich schon nach Schlagzeug
        let sum = 0.20 * heard[1] + 0.52 * (heard[0] * heard[1]).squareRoot() + 0.14 * max(heard[2], heard[3]) + 0.14 * loud
        return min(1, sum * (0.4 + d.energy))
    }

    /// Einigkeit als Spannungsbogen: im Intro lose, vor Höhepunkten machen immer mehr mit, danach löst es sich langsam.
    private mutating func agree(_ dt: Float, _ d: DanceFrame?, meter: Double, hz: Float, gather: Float) {
        var goal: Float = 0.05
        if let d {
            let full = fullness(d)
            // Zu einem neuen Song findet er sich erst über die ersten sechzehn Takte zusammen
            goal = max(0, full - 0.15)
            if let s = d.sinceDrop, !d.resting { goal += 0.6 * max(0, 1 - s * hz / Float(meter * 12)) * min(1, full * 1.8) }
            goal = max(goal, d.tension, 0.95 * gather) * (0.3 + 0.7 * warm)
        }
        goal = min(1, goal)
        order += (goal - order) * (1 - exp(-dt * (lastDrop < 3 ? 3 : goal > order ? 0.9 : 0.45)))
    }

    /// Alle Richtungen und Wege dieses Bildes. Die Punkte müssen sie dann nur noch mischen.
    private mutating func pose(_ dt: Float, _ beats: Double, hz: Float, side: Float, scale: Float) {
        let tau = 2 * Float.pi
        // Abgesetzt kommt er auf jedem Schlag an und ist dazwischen am schnellsten, sonst läuft er gleichmäßig. `lag` in Schlägen
        let count = Float(beats.truncatingRemainder(dividingBy: 2))
        func at(_ lag: Float) -> Float { run - (lag + 0.25 * crisp * sin(tau * (count - lag)) / tau) / span }
        // Schwung durch den Raum: auf Eins und in der Taktmitte unten außen, dazwischen durch die Mitte
        let quick = (1 - half) * max(0, min(1, (2.9 - hz) / 0.8))
        func sweep(_ lag: Float) -> SIMD3<Float> {
            func loop(_ q: Float) -> SIMD3<Float> { SIMD3(cos(tau * q) * side, -0.32 * cos(2 * tau * q), 0.6 * sin(tau * q)) }
            let q = at(lag)
            return loop(q * 2) * quick + loop(q) * (1 - quick) * 1.35
        }
        let all = share * scale
        // Langsame Songs winden sich ruhiger, da genügt ein kürzerer Weg; bei Ruf und Antwort gehört er vor allem den Hälften
        swoop = sweep(0) * (0.02 + 0.16 * order + 0.05 * all[3] * order) * min(1, 0.25 + 0.36 * hz) * (1 - 0.4 * all[1]) * scale
        carry = swoop * Self.ease(order * 1.5 - 0.1)
        loose = 0.13 * (1 - 0.8 * order) * scale

        // Wo die Stimmen sitzen: Bass unten, Gesang oben, Schlagzeug und Melodie an den Flanken; die Stellen wandern langsam
        let a = 0.45 * sin(drift * 0.31), b = 0.4 * sin(drift * 0.23 + 1)
        poles[0] = simd_normalize(SIMD3(a, -1, 0.35 + b))
        poles[1] = simd_normalize(SIMD3(1, a - 0.2, 0.35 + b))
        poles[2] = simd_normalize(SIMD3(b, 1, 0.35 + a))
        poles[3] = simd_normalize(SIMD3(-1, 0.45 + a, 0.35 - b))
        // Im Solo greift er weit aus, bei Ruf und Antwort tritt er hinter die beiden Hälften zurück
        let solo = (1 + 0.75 * all[2] - 0.55 * all[1]) * (1 - 0.35 * order) * scale
        for i in 0..<4 {
            let out = poles[i], across = simd_normalize(simd_cross(SIMD3(0.2, 0.25, 1), out)), up = simd_cross(out, across)
            func way(_ lag: Float) -> SIMD3<Float> {
                let q = tau * at(lag)
                switch Voice(rawValue: i)! {
                // Bass: schwer und groß, eine Schleife je Takt
                case .bass: return out * (0.09 + 0.11 * cos(2 * q)) + across * 0.20 * sin(2 * q)
                // Schlagzeug: enge Schleifen über zwei Schläge, im Kontrapunkt dazu noch schnellere
                case .drums:
                    let t = (count - lag) * .pi
                    return out * (0.10 + 0.10 * cos(t) + 0.035 * half * cos(2 * t)) + across * (0.10 * sin(t) + 0.035 * half * sin(2 * t))
                // Gesang: reckt sich weit hinaus und schaut sich langsam um
                case .vocals: return out * (0.22 + 0.10 * cos(q)) + across * 0.22 * sin(q) + up * 0.10 * cos(2 * q)
                // Melodie: Die Spitze schlängelt dem Ansatz hinterher
                case .melody: return out * (0.12 + 0.06 * cos(q)) + across * 0.19 * sin(2 * q) + up * 0.12 * cos(2 * q)
                }
            }
            let w = lead[i] * solo
            root[i] = way(0) * w; tip[i] = way(i == Voice.melody.rawValue ? 0.7 : 0.3) * w * 1.25
        }

        let lean = 0.6 * sin(drift * 0.19)
        row = simd_normalize(SIMD3(sin(lean) * side, cos(lean), 0.25 * sin(drift * 0.27)))
        // Ausgehend vom führenden Teil stecken sich immer mehr Punkte an
        pole += (poles * lead - pole) * (1 - exp(-dt * 1.2))

        // Kanon: drei Gegenden, je einen Schlag versetzt, je einiger, desto dichter hintereinander. Ruf und Antwort: oben und unten im Wechsel
        let late = 1.1 - 0.6 * order, canon = all[0] * (0.07 + 0.13 * order), call = all[1]
        let turn = tau * at(0), g = 0.5 + 0.5 * cos(turn), one = g * g * (3 - 2 * g), two = 1 - one
        let cross = simd_normalize(simd_cross(row, SIMD3(0, 0.1, 1)))
        let swing = cross * 0.17 * sin(2 * turn) + SIMD3(0, 0, 0.10) * cos(2 * turn)
        parts.0 = sweep(0) * canon + (row * 0.27 + swing) * one * call
        parts.1 = sweep(late) * canon
        parts.2 = sweep(2 * late) * canon - (row * 0.27 + swing) * two * call
    }

    private static func ease(_ x: Float) -> Float { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }

    /// Bewegt einen Punkt mit seinem Körperteil (ohne den gemeinsamen Weg `carry`) und sagt, wie sehr er gerade führt (0…1).
    func move(_ v: SIMD3<Float>, own: Float) -> (SIMD3<Float>, Float) {
        // Wer schon mitmacht: erst die Gegend um den führenden Teil, dann der Rest, jeder ein wenig früher oder später
        let key = 0.5 - 0.42 * simd_dot(v, pole) + 0.16 * (own - 0.5)
        let joined = Self.ease((order * 1.5 - key) * 2.2 + 0.4)
        var out = v + swoop * joined - carry
        // Lose treiben: langsame, große Wellen, Nachbarn fast gleich
        let q = SIMD3<Float>(v.y * 2.1 + v.z * 1.2 + drift + own * 0.7, v.z * 1.9 + v.x * 1.3 - drift * 0.83, v.x * 2.0 + v.y * 1.4 + drift * 0.71 + 2)
        out += sin(q) * (loose * (1 - 0.8 * joined))
        let s = simd_dot(v, row), high = Self.ease(s * 1.4 + 0.15), low = Self.ease(0.15 - s * 1.4)
        out += parts.0 * high + parts.1 * (1 - high - low) + parts.2 * low
        let c = simd_clamp((v * poles - 0.08) * 1.7, SIMD4(repeating: 0), SIMD4(repeating: 1)), w = c * c * (3 - 2 * c)
        out += root * (w * (1 - w)) + tip * (w * w)
        // Weites Ausgreifen weich abfangen
        let far = simd_length(out)
        return (far > 1.3 ? out * ((1.3 + (far - 1.3) * 0.5) / far) : out, simd_dot(w, lead))
    }
}
