import Foundation
import simd

/// So baut der Schwarm an einem Werk: Kleine Trupps schwirren über den Entwurf, ziehen die Kanten der Teile nach und legen dabei
/// die mitgebrachten Punkte ab. Ist alles gezogen, gehen sie prüfend noch einmal darüber. Reine Rechnung in Schwarm-Einheiten.
struct SwarmWorkshop {
    struct Site {
        let id: Int
        var part: SwarmFigure.Part
        /// Wie weit die Kante gezogen ist (0…1).
        var drawn: Float = 0
    }
    private struct Crew {
        enum Task { case fly(from: SIMD2<Float>, bow: Float), edge, fill, look }
        var pos = SIMD2<Float>(repeating: 0)
        var task = Task.look
        var site = -1
        var at: Float = 0
        var time: Float = 0.4
        /// Was nach dem Flug kommt.
        var next = Task.look
        var start: Float = 0
        /// Die letzten Orte (neuester zuletzt) – die Punkte eines Trupps ziehen als Schweif hinterher.
        var trail: [SIMD2<Float>] = []
    }

    private(set) var sites: [Site] = []
    private var crews = [Crew](repeating: Crew(), count: 6)
    /// Je Punkt: Teil (Index in `sites`), Stelle auf der Kante.
    private var post: [Int] = []
    private var along: [Float] = []
    private var nextID = 0
    private var clock: Float = 0
    /// „Bewegung reduzieren“: Die Umrisse stehen einfach da.
    var calm = false

    var isEmpty: Bool { sites.isEmpty }
    /// Diese Punkte gehören fest zu einem Trupp, alle anderen werden verbaut.
    private func works(_ i: Int) -> Bool { !calm && i % 4 == 0 }

    mutating func clear() { self = SwarmWorkshop(calm: calm) }
    init(calm: Bool = false) { self.calm = calm }

    // MARK: Entwurf

    /// Neuer Stand des Entwurfs. Teile, die es (etwa so) schon gab, bleiben gezogen; nur Neues wird gebaut.
    mutating func plan(_ parts: [SwarmFigure.Part], count: Int) {
        if sites.isEmpty { for c in crews.indices { crews[c].pos = Self.spin(Float(c) / 6 * 2 * .pi) * 0.5; crews[c].trail = [] } }
        var left = sites, fresh: [Site] = []
        for p in parts {
            func off(_ s: Site) -> Float {
                let d = s.part.box - p.box
                return s.part.round == p.round ? abs(d.x) + abs(d.y) + 0.6 * (abs(d.z) + abs(d.w)) : 9
            }
            if let k = left.indices.min(by: { off(left[$0]) < off(left[$1]) }), off(left[k]) < 0.45 {
                var s = left.remove(at: k)
                s.part = p
                if p.laid { s.drawn = 1 }
                fresh.append(s)
            } else {
                nextID += 1
                fresh.append(Site(id: nextID, part: p, drawn: p.laid || calm ? 1 : 0))
            }
        }
        let same = fresh.map(\.id) == sites.map(\.id)
        let old = sites
        sites = fresh
        for c in crews.indices where crews[c].site >= 0 {
            let id = old[crews[c].site].id
            if let k = sites.firstIndex(where: { $0.id == id }) { crews[c].site = k } else { crews[c].site = -1; crews[c].task = .look; crews[c].at = 0; crews[c].time = 0.15 }
        }
        guard !same || post.count != count else { return }
        // Jeder Punkt wählt sein Teil nach Länge der Kante. Kommt eines dazu, wechseln nur die Punkte, die es braucht
        let weight = sites.map { pow(Self.length($0.part), 0.8) * ($0.part.round ? 1.3 : 1) }
        post = (0..<count).map { i in
            sites.indices.min { a, b in -log(Self.hash(i, sites[a].id)) / weight[a] < -log(Self.hash(i, sites[b].id)) / weight[b] } ?? 0
        }
        // Auf der Kante gleichmäßig verteilt, sonst bleiben Lücken
        along = [Float](repeating: 0, count: count)
        for k in sites.indices {
            let own = (0..<count).filter { post[$0] == k && !works($0) }.sorted { Self.hash($0, 7) < Self.hash($1, 7) }
            for (n, i) in own.enumerated() { along[i] = (Float(n) + 0.5) / Float(own.count) }
        }
    }

    // MARK: Arbeit

    mutating func step(_ dt: Float) {
        guard !sites.isEmpty, !calm else { return }
        clock += dt
        let open = sites.filter { $0.drawn < 1 }.count
        // Viel zu tun: zügig. Sonst gemächlicher prüfen
        let pace: Float = open > 6 ? 1.6 : open > 0 ? 1.05 : 0.85
        for c in crews.indices {
            crews[c].at += dt * pace / crews[c].time
            let k = crews[c].site, e = min(1, crews[c].at)
            switch crews[c].task {
            case .fly(let from, let bow):
                let to = goal(crews[c]), d = to - from, s = e * e * (3 - 2 * e)
                crews[c].pos = from + d * s + SIMD2(-d.y, d.x) * bow * sin(s * .pi)
            case .edge:
                crews[c].pos = Self.edge(sites[k].part, crews[c].start + e)
                if crews[c].start == 0 { sites[k].drawn = max(sites[k].drawn, e) }
            case .fill: crews[c].pos = Self.fill(sites[k].part, e)
            case .look: break
            }
            crews[c].trail.append(crews[c].pos)
            if crews[c].trail.count > 34 { crews[c].trail.removeFirst() }
            if crews[c].at >= 1 { move(c) }
        }
    }

    private func goal(_ c: Crew) -> SIMD2<Float> {
        guard c.site >= 0 else { return c.pos }
        if case .fill = c.next { return Self.fill(sites[c.site].part, 0) }
        return Self.edge(sites[c.site].part, c.start)
    }

    /// Nächster Handgriff des Trupps.
    private mutating func move(_ c: Int) {
        var me = crews[c]
        me.at = 0
        if case .fly = me.task {
            me.task = me.next
            let long = Self.length(sites[me.site].part)
            if case .fill = me.task { me.time = min(2.2, 0.8 + 0.35 * long) } else { me.time = min(1.9, 0.55 + 0.3 * long) }
            crews[c] = me
            return
        }
        let taken = Set(crews.indices.filter { $0 != c }.map { crews[$0].site })
        let todo = sites.indices.filter { sites[$0].drawn < 1 && !taken.contains($0) }
        if let k = todo.min(by: { reach($0, me.pos) < reach($1, me.pos) }) {
            me.site = k; me.next = .edge; me.start = 0
        } else {
            // Lieber dorthin, wo gerade niemand ist – aber nie stehen bleiben
            let done = sites.indices.filter { sites[$0].drawn >= 1 && (sites.count == 1 || $0 != me.site) }
            guard let k = done.filter({ !taken.contains($0) }).randomElement() ?? done.randomElement() else { me.task = .look; me.time = 0.3; crews[c] = me; return }
            let b = sites[k].part.box
            me.site = k
            me.next = !sites[k].part.round && b.z * b.w > 0.05 && Bool.random() ? .fill : .edge
            me.start = Float.random(in: 0.05...0.95)
        }
        me.task = .fly(from: me.pos, bow: Float.random(in: 0.12...0.4) * (Bool.random() ? 1 : -1))
        me.time = 0.4 + 0.3 * min(2.5, simd_distance(me.pos, goal(me)))
        crews[c] = me
    }
    private func reach(_ k: Int, _ p: SIMD2<Float>) -> Float { simd_distance(Self.edge(sites[k].part, 0), p) }

    // MARK: Orte der Punkte

    func spot(_ i: Int, seed: Float) -> (pos: SIMD2<Float>, bright: Float) {
        guard !sites.isEmpty, post.indices.contains(i) else { return (.zero, 0.3) }
        if works(i) { return swarmed(crews[(i / 4) % crews.count], i, seed) }
        let k = post[i], s = along[i], site = sites[k]
        let maker = crews.first { $0.site == k }
        guard site.drawn >= s else {
            // Noch nicht verbaut: fliegt mit dem Trupp, der das Teil zieht, sonst mit irgendeinem
            var (p, b) = swarmed(maker ?? crews[i % crews.count], i, seed)
            b *= 0.8; p += Self.spin(seed * 40 + clock * 1.7) * 0.04
            return (p, b)
        }
        var bright: Float = site.part.round ? 0.72 : 0.52
        if let maker, case .edge = maker.task {
            // Frisch gezogen leuchtet nach
            var behind = maker.start + min(1, maker.at) - s
            behind -= behind.rounded(.down)
            if behind < maker.at { bright += 0.85 * exp(-behind * 7) }
        }
        let lane = (Self.hash(i, 11) - 0.5) * 0.022
        return (Self.edge(site.part, s) + SIMD2(lane, lane), bright)
    }

    /// Ein Punkt im Trupp: hängt etwas zurück und kreist dabei um dessen Bahn.
    private func swarmed(_ c: Crew, _ i: Int, _ seed: Float) -> (SIMD2<Float>, Float) {
        guard !c.trail.isEmpty else { return (c.pos, 0.5) }
        let lag = Self.hash(i, 3), at = max(0, c.trail.count - 1 - Int(lag * lag * 30))
        var wide: Float = 0.035
        switch c.task { case .fly: wide = 0.075; case .look: wide = 0.1; default: break }
        let turn = seed * 2 * .pi + clock * (2.4 + 2.6 * Self.hash(i, 5)) * (i % 8 == 0 ? 1 : -1)
        let r = wide * (0.35 + 0.9 * Self.hash(i, 9))
        return (c.trail[at] + SIMD2(cos(turn), sin(turn * 1.13)) * r, 1.15 - 0.6 * lag)
    }

    // MARK: Geometrie

    private static func spin(_ a: Float) -> SIMD2<Float> { SIMD2(cos(a), sin(a)) }
    private static func corner(_ p: SwarmFigure.Part) -> Float { min(p.round ? 9 : 0.06, p.box.z / 2, p.box.w / 2) }
    static func length(_ p: SwarmFigure.Part) -> Float { max(0.02, 2 * (p.box.z + p.box.w) - (8 - 2 * .pi) * corner(p)) }

    /// Stelle auf der abgerundeten Kante, im Uhrzeigersinn ab links oben.
    static func edge(_ p: SwarmFigure.Part, _ f: Float) -> SIMD2<Float> {
        let r = corner(p), w = p.box.z / 2 - r, h = p.box.w / 2 - r, q = r * .pi / 2, c = SIMD2(p.box.x, p.box.y)
        var d = (f - f.rounded(.down)) * length(p)
        let sides: [(SIMD2<Float>, SIMD2<Float>, Float)] = [(SIMD2(-w, h), SIMD2(1, 0), 2 * w), (SIMD2(w, h), SIMD2(0, -1), 2 * h), (SIMD2(w, -h), SIMD2(-1, 0), 2 * w), (SIMD2(-w, -h), SIMD2(0, 1), 2 * h)]
        for (from, along, long) in sides {
            let out = SIMD2(-along.y, along.x)
            if d <= long { return c + from + along * d + out * r }
            d -= long
            if d <= q { let a = d / max(q, 1e-5) * .pi / 2; return c + from + along * long + (out * cos(a) + along * sin(a)) * r }
            d -= q
        }
        return c + SIMD2(-w, h + r)
    }

    /// In Zeilen über die Fläche, als würde der Trupp sie beschreiben.
    private static func fill(_ p: SwarmFigure.Part, _ f: Float) -> SIMD2<Float> {
        let rows = max(1, min(4, (p.box.w / 0.16).rounded())), x = min(0.9999, f) * rows, row = x.rounded(.down), t = x - row
        let side = row.truncatingRemainder(dividingBy: 2) == 0 ? t : 1 - t, s = side * side * (3 - 2 * side)
        let y = 0.5 - (row + 0.5 + 0.5 * max(0, (t - 0.8) / 0.2) - 0.5 * max(0, (0.2 - t) / 0.2) * (row > 0 ? 1 : 0)) / rows
        return SIMD2(p.box.x + (s - 0.5) * p.box.z * 0.84, p.box.y + y * p.box.w * 0.84)
    }

    /// Fest gemischte Zahl 0…1 je Punkt und Kennung.
    private static func hash(_ i: Int, _ k: Int) -> Float {
        var x = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ k &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return max(1e-6, Float((x ^ (x >> 31)) >> 40) / Float(1 << 24))
    }
}

/// Skizzen, mit denen der Schwarm überlegt, solange vom Werk noch nichts zu sehen ist – angelehnt an die Aufbauten des Baukastens.
enum CreationSketch {
    static let all = ["kern", "werkbank", "strom", "waage", "buehne", "sterne"]

    /// Teile 0…1 innerhalb der Fläche. `aspect`: Breite durch Höhe, damit Kreise rund bleiben.
    static func parts(_ layout: String, aspect a: CGFloat) -> [CreationStage.Part] {
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CreationStage.Part { .init(box: CGRect(x: x, y: y, width: w, height: h)) }
        /// Kreis um eine Mitte, `d` als Anteil der kürzeren Seite.
        func disc(_ x: CGFloat, _ y: CGFloat, _ d: CGFloat) -> CreationStage.Part {
            let w = a > 1 ? d / a : d, h = a > 1 ? d : d * a
            return .init(box: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h), round: true)
        }
        func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> CreationStage.Part { .init(box: CGRect(x: x, y: y, width: w, height: 0.075), round: true) }
        switch layout {
        case "werkbank": return [box(0.05, 0.1, 0.4, 0.09), box(0.05, 0.25, 0.4, 0.09), box(0.05, 0.4, 0.4, 0.09), pill(0.05, 0.56, 0.24), disc(0.74, 0.34, 0.44), box(0.55, 0.66, 0.4, 0.2)]
        case "waage": return [box(0.04, 0.2, 0.26, 0.44), box(0.7, 0.2, 0.26, 0.44), disc(0.5, 0.42, 0.34), pill(0.32, 0.76, 0.36)]
        case "strom": return (0..<4).flatMap { i in [disc(0.12, 0.17 + 0.2 * CGFloat(i), 0.09), box(0.22, 0.1 + 0.2 * CGFloat(i), i % 2 == 0 ? 0.7 : 0.54, 0.13)] }
        case "sterne": return [disc(0.5, 0.45, 0.34), disc(0.2, 0.22, 0.16), disc(0.8, 0.2, 0.2), disc(0.17, 0.68, 0.2), disc(0.82, 0.7, 0.15), disc(0.5, 0.85, 0.13)]
        case "buehne": return [box(0.05, 0.08, 0.9, 0.56), disc(0.5, 0.36, 0.26), pill(0.05, 0.73, 0.27), pill(0.365, 0.73, 0.27), pill(0.68, 0.73, 0.27)]
        default: return [disc(0.5, 0.32, 0.5), pill(0.33, 0.64, 0.34), box(0.1, 0.78, 0.24, 0.12), box(0.38, 0.78, 0.24, 0.12), box(0.66, 0.78, 0.24, 0.12)]
        }
    }
}
