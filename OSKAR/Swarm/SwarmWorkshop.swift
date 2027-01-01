import Foundation
import simd

/// So baut der Schwarm an einem Werk: Der Großteil bleibt als Kugel am Platz, den er im Werk haben wird. Kleine Trupps fliegen von dort zu den
/// wirklichen Teilen der Seite und streichen darüber – hinter ihnen steht das Teil da (die Seite deckt es im selben Takt auf, siehe `Start`).
/// Er zeichnet selbst nichts, was es nicht gibt. Steht alles, gehen ein paar Trupps prüfend darüber. Reine Rechnung in Schwarm-Einheiten.
struct SwarmWorkshop {
    struct Site {
        let id: Int
        /// Mitte, Breite, Höhe.
        var box: SIMD4<Float>
        /// Das Teil steht oder wird gerade hingestellt.
        var begun: Bool
        /// Es hat sich verändert: Ein Trupp schaut noch einmal hin.
        var moved = false
    }
    /// Ein Trupp fängt an: In `seconds` streicht er über das Teil, von links nach rechts oder von oben nach unten (`down`).
    struct Start { var id: Int; var seconds: Double; var down: Bool }

    private enum Task { case rest, fly(from: SIMD2<Float>, bow: Float), sweep, fill, edge, press }
    private struct Crew {
        var pos = SIMD2<Float>(repeating: 0)
        var task = Task.rest, next = Task.rest
        var site = -1
        /// Ziel eines Tastendrucks beim Ausprobieren.
        var goal = SIMD2<Float>(repeating: 0)
        var at: Float = 0, time: Float = 0.3, start: Float = 0
        /// Die letzten Orte (neuester zuletzt) – die Punkte eines Trupps ziehen als Schweif hinterher.
        var trail: [SIMD2<Float>] = []
        var resting: Bool { if case .rest = task { true } else { false } }
        var pressing: Bool {
            if case .press = task { return true }
            if case .fly = task, case .press = next { return true }
            return false
        }
        var sweeping: Bool { if case .sweep = task { true } else { false } }
    }

    private(set) var sites: [Site] = []
    private var starts: [Start] = []
    private var crews = [Crew](repeating: Crew(), count: 6)
    private var presses: [SIMD2<Float>] = []
    /// Die Kugel: Mitte und Halbmesser, und wohin sie gleitet.
    private var body = SIMD3<Float>(0, 0, 0.9), home = SIMD3<Float>(0, 0, 0.9)
    private var active = false
    private var clock: Float = 0
    /// „Bewegung reduzieren“: Der Schwarm sitzt nur an seinem Platz.
    var calm = false

    init(calm: Bool = false) { self.calm = calm }
    var isEmpty: Bool { !active }
    mutating func clear() { self = SwarmWorkshop(calm: calm) }
    mutating func takeStarts() -> [Start] { defer { starts.removeAll() }; return starts }

    // MARK: Was es zu tun gibt

    mutating func plan(_ parts: [SwarmFigure.Part]) {
        active = true
        if let h = parts.first(where: \.home) { home = SIMD3(h.box.x, h.box.y, max(0.12, min(h.box.z, h.box.w) * 0.42)) }
        let old = sites
        sites = parts.filter { !$0.home }.map { p in
            guard var s = old.first(where: { $0.id == p.id }) else { return Site(id: p.id, box: p.box, begun: p.built) }
            let d = s.box - p.box
            if s.begun, abs(d.z) + abs(d.w) > 0.12 { s.moved = true }
            s.box = p.box
            s.begun = s.begun || p.built
            return s
        }
        for c in crews.indices where crews[c].site >= 0 {
            let id = old[crews[c].site].id
            if let k = sites.firstIndex(where: { $0.id == id }) { crews[c].site = k } else { release(c) }
        }
    }

    /// Beim Ausprobieren wurde hier wirklich etwas gedrückt: Der nächste freie Trupp ist sofort da.
    mutating func press(_ p: SIMD2<Float>) {
        guard !calm else { return }
        if let c = crews.indices.filter({ !crews[$0].sweeping && !crews[$0].pressing }).min(by: { simd_distance(crews[$0].pos, p) < simd_distance(crews[$1].pos, p) }) {
            crews[c].site = -1
            crews[c].goal = p
            crews[c].next = .press
            launch(c, to: p, hurry: 0.55)
        } else if presses.count < 6 { presses.append(p) }
    }

    private mutating func release(_ c: Int) { crews[c].site = -1; crews[c].task = .rest; crews[c].at = 0; crews[c].time = 0.15 }
    private mutating func launch(_ c: Int, to p: SIMD2<Float>, hurry: Float = 1) {
        crews[c].task = .fly(from: crews[c].pos, bow: Float.random(in: 0.1...0.32) * (Bool.random() ? 1 : -1))
        crews[c].at = 0
        crews[c].time = (0.36 + 0.24 * min(2.5, simd_distance(crews[c].pos, p))) * hurry
    }

    // MARK: Arbeit

    mutating func step(_ dt: Float) {
        guard active else { return }
        clock += dt
        body += (home - body) * (1 - exp(-dt * 3.2))
        guard !calm else { return }
        let open = sites.filter { !$0.begun }.count
        // Viel zu tun: zügig. Sonst gemächlicher prüfen
        let pace: Float = open > 14 ? 2.4 : open > 6 ? 1.6 : open > 0 ? 1.15 : 0.85
        for c in crews.indices {
            // Ein begonnener Strich behält sein Tempo, die Seite deckt im selben auf
            crews[c].at += dt * (crews[c].sweeping ? 1 : pace) / crews[c].time
            let k = crews[c].site, e = min(1, crews[c].at)
            switch crews[c].task {
            case .rest: crews[c].pos = SIMD2(body.x, body.y) + Self.spin(Float(c) / 6 * 2 * .pi + clock * 0.4) * body.z
            case .fly(let from, let bow):
                let to = target(crews[c]), d = to - from, s = e * e * (3 - 2 * e)
                crews[c].pos = from + d * s + SIMD2(-d.y, d.x) * bow * sin(s * .pi)
            case .sweep: crews[c].pos = Self.front(sites[k].box, e)
            case .fill: crews[c].pos = Self.fill(sites[k].box, e)
            case .edge: crews[c].pos = Self.edge(sites[k].box, crews[c].start + e * 0.5)
            case .press: crews[c].pos = crews[c].goal
            }
            crews[c].trail.append(crews[c].pos)
            if crews[c].trail.count > 34 { crews[c].trail.removeFirst() }
            if crews[c].at >= 1 { move(c, pace: pace) }
        }
    }

    private func target(_ c: Crew) -> SIMD2<Float> {
        guard c.site >= 0 else { if case .press = c.next { return c.goal }; return SIMD2(body.x, body.y) }
        let b = sites[c.site].box
        switch c.next {
        case .sweep: return Self.front(b, 0)
        case .fill: return Self.fill(b, 0)
        default: return Self.edge(b, c.start)
        }
    }

    /// Nächster Handgriff des Trupps.
    private mutating func move(_ c: Int, pace: Float) {
        if case .fly = crews[c].task {
            let me = crews[c]
            crews[c].task = me.next
            crews[c].at = 0
            switch me.next {
            case .sweep:
                let b = sites[me.site].box, down = Self.down(b), long = down ? b.w : b.z
                guard !sites[me.site].begun else { crews[c].task = .fill; crews[c].time = 0.6; return }
                crews[c].time = (0.42 + 0.3 * min(3, long)) / pace
                sites[me.site].begun = true
                starts.append(.init(id: sites[me.site].id, seconds: Double(crews[c].time), down: down))
            case .press: crews[c].time = 0.34
            case .rest: crews[c].time = Float.random(in: 0.5...2)
            default: crews[c].time = min(2.4, 0.9 + 0.35 * (sites[me.site].box.z + sites[me.site].box.w))
            }
            return
        }
        crews[c].site = -1
        if !presses.isEmpty {
            crews[c].goal = presses.removeFirst()
            crews[c].next = .press
            launch(c, to: crews[c].goal, hurry: 0.55)
            return
        }
        let taken = Set(crews.indices.filter { $0 != c }.map { crews[$0].site })
        func pick(_ list: [Int], _ next: Task) {
            guard let k = list.min(by: { reach($0, crews[c].pos) < reach($1, crews[c].pos) }) else { return }
            crews[c].site = k
            crews[c].next = next
            crews[c].start = Float.random(in: 0...1)
            sites[k].moved = false
            launch(c, to: target(crews[c]))
        }
        let todo = sites.indices.filter { !sites[$0].begun && !taken.contains($0) }
        if !todo.isEmpty { pick(todo, .sweep); return }
        let moved = sites.indices.filter { sites[$0].moved && !taken.contains($0) }
        if !moved.isEmpty { pick(moved, .fill); return }
        // Alles steht: Nur wenige Trupps sind noch prüfend unterwegs, der Rest ist wieder Teil der Kugel
        let out = crews.indices.filter { $0 != c && !crews[$0].resting && crews[$0].site >= 0 }.count
        let free = sites.indices.filter { !taken.contains($0) }
        if out < min(3, sites.count), let k = free.randomElement() {
            pick([k], sites[k].box.z * sites[k].box.w > 0.05 && Bool.random() ? .fill : .edge)
        } else if crews[c].resting {
            crews[c].at = 0; crews[c].time = Float.random(in: 0.4...1.4)
        } else {
            crews[c].next = .rest
            launch(c, to: SIMD2(body.x, body.y))
        }
    }
    /// Nah zuerst, aber im Großen von oben nach unten.
    private func reach(_ k: Int, _ p: SIMD2<Float>) -> Float { simd_distance(Self.front(sites[k].box, 0), p) + Float(k) * 0.35 }

    // MARK: Orte der Punkte

    func spot(_ i: Int, seed: Float) -> (pos: SIMD2<Float>, bright: Float) {
        // Etwas weniger als die Hälfte arbeitet, der Rest bleibt die Kugel
        guard !calm, Self.hash(i, 1) < 0.46 else { return ball(i) }
        let c = crews[min(crews.count - 1, Int(Self.hash(i, 2) * Float(crews.count)))]
        switch c.task {
        case .rest: return ball(i)
        case .sweep where c.site >= 0: return curtain(c, i)
        default: return swarmed(c, i, seed)
        }
    }

    /// Ein Punkt auf der langsam drehenden Kugel.
    private func ball(_ i: Int) -> (SIMD2<Float>, Float) {
        let y = 2 * Self.hash(i, 21) - 1, a = Self.hash(i, 22) * 2 * .pi + (calm ? 0 : clock * 0.45), r = (1 - y * y).squareRoot()
        let z = sin(a) * r, puff = 1 + (calm ? 0 : 0.035 * sin(clock * 1.9 + y * 3)) + 0.05 * (Self.hash(i, 23) - 0.5)
        return (SIMD2(body.x, body.y) + SIMD2(cos(a) * r, y) * body.z * puff, 0.62 + 0.3 * z)
    }

    /// Punkte an der Kante, hinter der das Teil schon steht: vorn dicht und hell, dahinter verglühend.
    private func curtain(_ c: Crew, _ i: Int) -> (SIMD2<Float>, Float) {
        let b = sites[c.site].box, down = Self.down(b), e = min(1, c.at)
        let lag = pow(Self.hash(i, 3), 2.2), across = Self.hash(i, 9) - 0.5 + 0.03 * sin(clock * (3 + 4 * Self.hash(i, 5)) + Float(i))
        let long = down ? b.w : b.z, wide = (down ? b.z : b.w) * 1.06 + 0.02
        let f = (-0.1 + 1.2 * e) * long - lag * min(0.5, long * 0.45) + 0.02 * sin(clock * 6 + Float(i) * 1.7)
        let p = down ? SIMD2(b.x + across * wide, b.y + b.w / 2 - f) : SIMD2(b.x - b.z / 2 + f, b.y + across * wide)
        return (p, 1.2 - 0.95 * lag)
    }

    /// Ein Punkt im Trupp: hängt etwas zurück und kreist dabei um dessen Bahn.
    private func swarmed(_ c: Crew, _ i: Int, _ seed: Float) -> (SIMD2<Float>, Float) {
        guard !c.trail.isEmpty else { return (c.pos, 0.5) }
        let lag = Self.hash(i, 3), at = max(0, c.trail.count - 1 - Int(lag * lag * 30))
        var wide: Float = 0.05
        switch c.task {
        case .fly: wide = 0.07
        case .press: wide = 0.05 + 0.16 * min(1, c.at)
        default: break
        }
        let turn = seed * 2 * .pi + clock * (2.4 + 2.6 * Self.hash(i, 5)) * (i % 8 < 4 ? 1 : -1)
        let r = wide * (0.35 + 0.9 * Self.hash(i, 9))
        return (c.trail[at] + SIMD2(cos(turn), sin(turn * 1.13)) * r, 1.05 - 0.6 * lag)
    }

    // MARK: Geometrie

    private static func spin(_ a: Float) -> SIMD2<Float> { SIMD2(cos(a), sin(a)) }
    private static func down(_ b: SIMD4<Float>) -> Bool { b.w > 0.5 && b.w > b.z * 0.45 }

    /// Mitte der Kante beim Darüberstreichen; läuft wie die Maske der Seite etwas vor und hinter dem Teil (−10 … 110 %).
    private static func front(_ b: SIMD4<Float>, _ e: Float) -> SIMD2<Float> {
        let f = -0.1 + 1.2 * e
        return down(b) ? SIMD2(b.x, b.y + b.w * (0.5 - f)) : SIMD2(b.x + b.z * (f - 0.5), b.y)
    }

    /// Stelle auf dem Rand, im Uhrzeigersinn ab links oben.
    private static func edge(_ b: SIMD4<Float>, _ f: Float) -> SIMD2<Float> {
        let w = b.z / 2, h = b.w / 2, c = SIMD2(b.x, b.y)
        var d = (f - f.rounded(.down)) * 4 * (w + h)
        if d <= 2 * w { return c + SIMD2(d - w, h) }
        d -= 2 * w
        if d <= 2 * h { return c + SIMD2(w, h - d) }
        d -= 2 * h
        if d <= 2 * w { return c + SIMD2(w - d, -h) }
        return c + SIMD2(-w, d - 2 * w - h)
    }

    /// In Zeilen über die Fläche.
    private static func fill(_ b: SIMD4<Float>, _ f: Float) -> SIMD2<Float> {
        let rows = max(1, min(4, (b.w / 0.16).rounded())), x = min(0.9999, f) * rows, row = x.rounded(.down), t = x - row
        let side = row.truncatingRemainder(dividingBy: 2) == 0 ? t : 1 - t, s = side * side * (3 - 2 * side)
        let y = 0.5 - (row + 0.5 + 0.5 * max(0, (t - 0.8) / 0.2) - 0.5 * max(0, (0.2 - t) / 0.2) * (row > 0 ? 1 : 0)) / rows
        return SIMD2(b.x + (s - 0.5) * b.z * 0.84, b.y + y * b.w * 0.84)
    }

    /// Fest gemischte Zahl 0…1 je Punkt und Kennung.
    private static func hash(_ i: Int, _ k: Int) -> Float {
        var x = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ k &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return max(1e-6, Float((x ^ (x >> 31)) >> 40) / Float(1 << 24))
    }
}
