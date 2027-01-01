import CoreGraphics
import Foundation

/// Merkt sich, wo auf einer Zeichnung schon etwas ist, und sucht für Beschriftungen die freieste Stelle.
struct BoardRoom {
    private(set) var dots: [CGPoint] = []
    private(set) var boxes: [CGRect] = []
    struct Disc { var center: CGPoint, rx: CGFloat, ry: CGFloat; var named = false, solid = false }
    private(set) var discs: [Disc] = []
    /// Außerhalb davon steht ungern etwas (nil = Zeichnung wächst mit).
    var limit: CGRect?
    /// Wie ungern (Achsenkreuz: gar nicht, Teilbild: nur wenn drinnen alles voll ist).
    var strict: CGFloat = 14

    mutating func line(_ p: [CGPoint], every: CGFloat) {
        for (a, b) in zip(p, p.dropFirst()) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / every))
            for i in 0...n { let f = CGFloat(i) / CGFloat(n); dots.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)) }
        }
    }
    mutating func disc(_ d: Disc) { discs.append(d) }
    mutating func box(_ r: CGRect) { boxes.append(r) }

    func cost(_ r: CGRect, inside: CGPoint? = nil) -> CGFloat {
        let near = r.insetBy(dx: -2, dy: -1)
        var c = CGFloat(min(8, dots.reduce(0) { $0 + (near.contains($1) ? 1 : 0) })) * 1.5
        for b in boxes { let x = b.intersection(r.insetBy(dx: -3, dy: 0)); if !x.isNull, x.width > 0.5, x.height > 0.5 { c += 10 + 10 * x.width * x.height / max(1, r.width * r.height) } }
        // In einem fremden Kreis läse sich der Name wie dessen Beschriftung
        for d in discs {
            if let inside, abs(d.center.x - inside.x) < 1, abs(d.center.y - inside.y) < 1 { continue }
            let x = min(max(d.center.x, r.minX), r.maxX) - d.center.x, y = min(max(d.center.y, r.minY), r.maxY) - d.center.y
            if pow(x / max(1, d.rx), 2) + pow(y / max(1, d.ry), 2) < 1 { c += 6 }
        }
        if let limit, !limit.insetBy(dx: -1, dy: -1).contains(r) { c += strict }
        return c
    }

    mutating func replace(_ i: Int, _ r: CGRect) { boxes[i] = r }
    /// Trifft etwas, das ab diesen Stellen dazugekommen ist, das Feld?
    func hit(_ r: CGRect, dots from: Int, discs first: Int) -> Bool {
        dots[from...].reduce(0) { $0 + (r.insetBy(dx: 1, dy: 1).contains($1) ? 1 : 0) } > 1 || discs[first...].contains { r.contains($0.center) }
    }

    /// Beste Stelle unter den Vorschlägen (Mitte, Abzug fürs Abweichen vom Wunschplatz); sie gilt danach als belegt.
    mutating func place(_ size: CGSize, _ spots: [(at: CGPoint, off: CGFloat)], inside: CGPoint? = nil) -> CGPoint {
        func rect(_ p: CGPoint) -> CGRect { CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height) }
        var best = spots[0].at, least = CGFloat.infinity
        for s in spots {
            let c = cost(rect(s.at), inside: inside) + s.off
            if c < least { least = c; best = s.at }
            if c <= 0 { break }
        }
        boxes.append(rect(best))
        return best
    }

    /// Rings um einen Punkt, immer weiter weg. `first` = Wunschrichtung in Grad (0 = rechts, 90 = oben).
    static func around(_ c: CGPoint, _ size: CGSize, rx: CGFloat, ry: CGFloat, gap: CGFloat, first: Double) -> [(at: CGPoint, off: CGFloat)] {
        (0..<4).flatMap { ring in
            [0, 45, -45, 90, -90, 135, -135, 180].map { turn -> (at: CGPoint, off: CGFloat) in
                let a = (first + Double(turn)) * .pi / 180, d = gap * (1 + CGFloat(ring) * 1.1)
                return (CGPoint(x: c.x + cos(a) * (rx + d + size.width / 2), y: c.y - sin(a) * (ry + d + size.height / 2)), CGFloat(ring) * 1.2 + CGFloat(abs(turn)) / 90 * 0.5)
            }
        }
    }
}

/// Freie Zeichnung aus Kreisen, Linien und Namen (Koordinaten 0…100 quer, 0…60 hoch, Ursprung links unten).
/// Alle Formen eines Blocks werden zusammen gesetzt: Erst steht fest, wo Linien laufen, dann suchen sich die Namen freie Plätze.
@MainActor
enum BoardDrawing {
    struct Sheet {
        var wide: Double = 100, high: Double = 60
        var size: CGSize
        var unit: CGFloat
        var room = BoardRoom()
        /// Benanntes, an dem Linien und Pfeile ansetzen können.
        var anchors: [String: BoardRoom.Disc] = [:]
        /// Teilbild: Ausschnitt des Blatts, das das Modell sich vorstellt; bekommt einen Rahmen und eine Überschrift.
        var region: CGRect?
        var framed = false, fresh = true
        /// Gesetzte Namen: Läuft später eine Linie hindurch, rücken sie zur Seite.
        fileprivate var labels: [Label] = []
        fileprivate var legend: [String: BoardColor] = [:]
        /// Züge, die schon zu dieser Zeichnung gehören, und welche davon sich verschieben.
        var count = 0
        var moves: [(range: Range<Int>, by: CGVector)] = []
        var k: CGFloat { size.width / wide }
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - (region?.minX ?? 0)) * k, y: size.height - (y - (region?.minY ?? 0)) * k) }
        init(region r: CGRect, width: CGFloat, height: CGFloat, unit: CGFloat) {
            self.init("\(r.width) \(r.height)", width: width, height: height, unit: unit)
            region = r
        }
        init(_ body: String, width: CGFloat, height: CGFloat, unit: CGFloat) {
            let n = body.contains(where: { $0.isLetter && $0 != "x" }) ? [] : BoardPicture.numbers(body)
            if n.count > 1, n[0] > 1, n[1] > 1 { wide = n[0]; high = n[1] }
            let k = min(width / wide, height / high)
            size = CGSize(width: wide * k, height: high * k); self.unit = unit
        }
    }

    nonisolated static func isShape(_ k: BoardLine.Kind) -> Bool { [.line, .arrow, .circle, .polygon, .arc, .angle, .word].contains(k) }

    /// Eine Form: ihre Striche und die Namen, die noch einen Platz brauchen.
    private struct Shape { var inks: [BoardInk] = []; var names: [Label] = [] }
    fileprivate struct Label {
        var box: BoardBox, spots: (CGSize) -> [(at: CGPoint, off: CGFloat)], inside: CGPoint?
        /// Worauf der Name zeigt, wenn er weiter weg stehen muss (nil = freier Text).
        var aim: BoardRoom.Disc?
        var range = 0..<0, slot = 0
        var movable = true
    }

    /// Sucht einen Platz, an dem der Name nichts berührt: erst am Wunschort, dann kleiner geschrieben, dann im weiteren Umkreis mit Hinweislinie.
    /// Gibt es keinen, bleibt er weg – übereinander steht nie etwas.
    private static func settle(_ l: Label, _ s: inout Sheet) -> (box: BoardBox, at: CGPoint, lead: [BoardInk])? {
        func rect(_ b: BoardBox, _ p: CGPoint) -> CGRect { CGRect(x: p.x - b.width / 2, y: p.y - b.height / 2, width: b.width, height: b.height) }
        var best: (box: BoardBox, at: CGPoint, cost: CGFloat)?
        for q in [1, 0.86, 0.74] as [CGFloat] {
            let b = q == 1 ? l.box : l.box.scaled(q)
            var here: (at: CGPoint, cost: CGFloat, total: CGFloat)?
            for p in l.spots(CGSize(width: b.width, height: b.height)) {
                let c = s.room.cost(rect(b, p.at), inside: l.inside)
                if here == nil || c + p.off < here!.total { here = (p.at, c, c + p.off) }
                if c + p.off <= 0 { break }
            }
            guard let here else { return nil }
            if best == nil || here.cost < best!.cost { best = (b, here.at, here.cost) }
            if best!.cost <= 1.5, !s.framed || CGRect(origin: .zero, size: s.size).insetBy(dx: -1, dy: -1).contains(rect(best!.box, best!.at)) { return (best!.box, best!.at, []) }
        }
        let b = l.box.scaled(0.86), from = l.aim?.center ?? l.spots(CGSize(width: b.width, height: b.height))[0].at
        for ring in 2..<26 {
            var here: (at: CGPoint, cost: CGFloat)?
            for i in 0..<20 {
                let a = CGFloat(i) / 20 * 2 * .pi, d = s.unit * 0.55 * CGFloat(ring), p = CGPoint(x: from.x + cos(a) * d * 1.3, y: from.y - sin(a) * d)
                if s.framed, let limit = s.room.limit, !limit.contains(rect(b, p)) { continue }
                let c = s.room.cost(rect(b, p))
                if here == nil || c < here!.cost { here = (p, c) }
            }
            guard let here, here.cost <= (ring > 12 ? 5 : 1.5) else { continue }
            guard let aim = l.aim else { return (b, here.at, []) }
            let r = rect(b, here.at), e = CGPoint(x: min(max(aim.center.x, r.minX), r.maxX), y: min(max(aim.center.y, r.minY), r.maxY)), len = hypot(e.x - aim.center.x, e.y - aim.center.y)
            let rim = min(1, max(aim.rx, aim.ry) / max(1, len)), start = CGPoint(x: aim.center.x + (e.x - aim.center.x) * rim, y: aim.center.y + (e.y - aim.center.y) * rim)
            let far = len * (1 - rim) > s.unit * 0.9
            // Auch die Hinweislinie läuft durch keinen fremden Kreis
            let crosses = far && s.room.discs.contains { d in
                d.named && hypot(d.center.x - aim.center.x, d.center.y - aim.center.y) > 1
                    && (1...24).contains { let f = CGFloat($0) / 24; return hypot((start.x + (e.x - start.x) * f - d.center.x) / d.rx, (start.y + (e.y - start.y) * f - d.center.y) / d.ry) < 1 }
            }
            let struck = far && s.room.boxes.contains { box in
                (1...24).contains { let f = CGFloat($0) / 24; return box.contains(CGPoint(x: start.x + (e.x - start.x) * f, y: start.y + (e.y - start.y) * f)) }
            }
            if crosses || struck { continue }
            return (b, here.at, far ? BoardPen.stroke([start, CGPoint(x: e.x + (start.x - e.x) * 0.12, y: e.y + (start.y - e.y) * 0.12)], width: s.unit * 0.06, color: b.inks.first?.color, light: 0.45, speed: 1200) : [])
        }
        if s.framed {
            // Im Teilbild ist alles voll: Der Text wird zur Zeile unter dem Rahmen
            let low = max(s.size.height, s.room.boxes.filter { !$0.isNull }.map(\.maxY).max() ?? 0), c = b.width > s.size.width ? b.scaled(s.size.width / b.width) : b
            return (c, CGPoint(x: s.size.width / 2, y: low + s.unit * 0.4 + c.height / 2), [])
        }
        return best.flatMap { $0.cost < 6 ? ($0.box, $0.at, []) : nil }
    }

    // MARK: Teilbilder

    /// Rahmen und Überschrift eines Teilbilds.
    static func open(_ s: inout Sheet, caption: String) -> [BoardInk] {
        s.framed = true
        s.room.limit = CGRect(origin: .zero, size: s.size); s.room.strict = 4
        let ring = BoardPen.frame(CGRect(origin: .zero, size: s.size), corner: s.unit * 0.5)
        s.room.line(ring, every: s.unit * 0.22)
        var out = BoardPen.stroke(ring, width: s.unit * 0.09, light: 0.5, speed: 2200, piece: 60)
        if !caption.isEmpty {
            let b = BoardMath.paragraph(caption, size: s.unit, width: s.size.width, centered: true), c = CGPoint(x: s.size.width / 2, y: -s.unit * 0.45 - b.height / 2)
            s.room.box(CGRect(x: c.x - b.width / 2, y: c.y - b.height / 2, width: b.width, height: b.height))
            out = BoardPicture.put(b, center: c) + out
        }
        return out
    }

    /// Mitte einer Form in Blattkoordinaten; nil, wenn sie an #Namen hängt.
    static func center(_ l: BoardLine) -> CGPoint? {
        let head = BoardPicture.parts(l.body)[0], n = BoardPicture.numbers(head)
        guard !head.contains("#"), n.count > 1 else { return nil }
        guard [.line, .arrow, .polygon].contains(l.kind) else { return CGPoint(x: n[0], y: n[1]) }
        let p = stride(from: 0, to: n.count - 1, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        return CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
    }
    static func ids(_ l: BoardLine) -> [String] { BoardPicture.parts(l.body)[0].matches(of: /#([\p{L}\p{N}_-]*[\p{L}\p{N}_])/).map { String($0.1).lowercased() } }

    /// Malt das Modell mehrere gerahmte Bilder auf ein Blatt, wird jedes ein eigenes Teilbild und damit groß genug.
    /// `known`: Es gibt schon Teilbilder, dann zählt auch ein einzelner Rahmen.
    static func panels(_ lines: [BoardLine], known: Bool) -> (panels: [(region: CGRect, caption: String, lines: [BoardLine])], rest: [BoardLine]) {
        func box(_ l: BoardLine) -> CGRect? {
            guard l.kind == .polygon, !l.filled else { return nil }
            let n = BoardPicture.numbers(BoardPicture.parts(l.body)[0])
            guard n.count == 4 || n.count == 8 || n.count == 10 else { return nil }
            let x = Set(stride(from: 0, to: n.count, by: 2).map { n[$0] }), y = Set(stride(from: 1, to: n.count, by: 2).map { n[$0] })
            guard x.count == 2, y.count == 2 else { return nil }
            return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!)
        }
        let boxes = lines.compactMap(box).filter { b in b.width >= 15 && b.width <= 62 && b.height >= 10 && lines.filter { $0.kind != .word && $0.kind != .polygon && center($0).map(b.contains) == true }.count > 1 }
        let frames = boxes.enumerated().filter { i, b in !boxes.enumerated().contains { $0.offset != i && $0.element.contains(b) && ($0.element != b || $0.offset < i) } }.map(\.element)
        guard !frames.isEmpty else { return ([], lines) }
        var inside = [[BoardLine]](repeating: [], count: frames.count), rest: [BoardLine] = [], home: [String: Int] = [:]
        func near(_ c: CGPoint, _ f: CGRect) -> CGFloat { hypot(max(f.minX - c.x, 0, c.x - f.maxX), max(f.minY - c.y, 0, c.y - f.maxY)) }
        for l in lines {
            if let b = box(l), frames.contains(b) { continue }
            var at = ids(l).lazy.compactMap { home[$0] }.first
            if at == nil, let c = center(l) { at = frames.indices.min { near(c, frames[$0]) < near(c, frames[$1]) }.flatMap { near(c, frames[$0]) <= (l.kind == .word ? 9 : 1) ? $0 : nil } }
            if let at { inside[at].append(l); if let id = l.id { home[id] = at } } else { rest.append(l) }
        }
        guard known || frames.count > 1 || rest.isEmpty else { return ([], lines) }
        return (frames.indices.map { i in
            // Ragt etwas über den Rand, wächst der Rahmen mit
            var f = frames[i]
            for l in inside[i] where l.kind == .circle {
                let n = BoardPicture.numbers(BoardPicture.parts(l.body)[0])
                if n.count > 2 { let ry = n.count > 3 ? n[3] : n[2]; f = f.union(CGRect(x: n[0] - n[2] - 1.5, y: n[1] - ry - 1.5, width: n[2] * 2 + 3, height: ry * 2 + 3)) }
            }
            // Text am oberen oder unteren Rand ist die Überschrift
            let title = inside[i].firstIndex { l in l.kind == .word && center(l).map { $0.y > frames[i].maxY - frames[i].height * 0.22 || $0.y < frames[i].minY + frames[i].height * 0.12 } == true && word(l).count > 5 }
            let caption = title.map { word(inside[i].remove(at: $0)) } ?? ""
            return (f, caption, inside[i])
        }, rest)
    }

    /// Räumt auf, was Modelle in Namen stecken: „Na+ gelb“ ist ein gelber Kreis namens Na+, „Rahmen 1“ gehört nicht an die Tafel.
    static func tidy(_ l: BoardLine) -> BoardLine {
        guard isShape(l.kind), l.kind != .word else { return l }
        var l = l, p = BoardPicture.parts(l.body)
        for i in p.indices.dropFirst() {
            var w = p[i].split(separator: " ").map(String.init)
            for last in [true, false] {
                guard w.count > 1, let c = BoardScript.color((last ? w.last! : w[0]).trimmingCharacters(in: CharacterSet(charactersIn: "(),"))) else { continue }
                if l.color == nil { l.color = c }
                if last { w.removeLast() } else { w.removeFirst() }
            }
            p[i] = w.joined(separator: " ")
            if p[i].range(of: #"^(rahmen|panel|kasten|box|frame|bild)\s*\d*$"#, options: [.regularExpression, .caseInsensitive]) != nil { p[i] = "" }
        }
        l.body = p.joined(separator: "; ")
        return l
    }

    static func draw(_ raw: [BoardLine], _ s: inout Sheet) -> [BoardInk] {
        var lines = raw.map(tidy)
        s.moves = []; s.fresh = false
        let dotsBefore = s.room.dots.count, discsBefore = s.room.discs.count
        let t = s.unit * 0.12, font = s.unit * 0.92, every = s.unit * 0.22
        func names(_ l: BoardLine) -> [String] { BoardPicture.parts(l.body).dropFirst().filter { !$0.isEmpty } }
        func values(_ l: BoardLine) -> [Double] { BoardPicture.numbers(BoardPicture.parts(l.body)[0]) }

        // Derselbe Name an mehreren Kreisen, in die er nicht passt: Farbe plus Legende statt überall dasselbe Wort
        var news: [(name: String, color: BoardColor)] = [], crowd: [String: Int] = [:]
        for l in lines where l.kind == .circle {
            let n = values(l)
            guard n.count > 2, let name = names(l).first, fit(BoardPicture.label(name, size: font), .init(center: .zero, rx: CGFloat(n[2]) * s.k, ry: CGFloat(n.count > 3 ? n[3] : n[2]) * s.k)) == nil else { continue }
            crowd[name, default: 0] += 1
        }
        for i in lines.indices where lines[i].kind == .circle {
            guard let name = names(lines[i]).first, crowd[name, default: 0] > 1 || (crowd[name] != nil && s.legend[name] != nil) else { continue }
            if s.legend[name] == nil {
                let used = Set(s.legend.values), c = lines[i].color.flatMap { used.contains($0) ? nil : $0 } ?? [BoardColor.gelb, .gruen, .blau, .rosa, .orange, .violett].first { !used.contains($0) } ?? .weiss
                s.legend[name] = c; news.append((name, c))
            }
            lines[i].color = s.legend[name]
            lines[i].body = BoardPicture.parts(lines[i].body)[0]
        }

        // Zuerst Kreise und Wörter: Linien dürfen sich auf sie beziehen, auch wenn sie erst danach kommen
        var fits: [Int: CGFloat] = [:]
        for l in lines {
            let n = values(l)
            if l.kind == .circle, n.count >= 3 {
                var d = BoardRoom.Disc(center: s.at(n[0], n[1]), rx: max(2, CGFloat(n[2]) * s.k), ry: max(2, CGFloat(n.count > 3 ? n[3] : n[2]) * s.k))
                let own = names(l).first.flatMap { fit(BoardPicture.label($0, size: font), d) }
                d.named = own != nil; d.solid = true
                s.room.disc(d)
                if let id = l.id { s.anchors[id] = d }
                if let q = own { fits[Int(d.rx.rounded())] = min(fits[Int(d.rx.rounded())] ?? 1, q) }
            }
        }
        // Heißt ein Wort wie ein Kreis („wort #o“ zu „kreis #o“), bleibt der Name beim Kreis: Linien hängen an der Form
        for l in lines where l.kind == .word {
            let n = values(l)
            if n.count >= 2, let id = l.id, s.anchors[id]?.solid != true {
                let b = BoardPicture.label(word(l), size: font)
                s.anchors[id] = .init(center: s.at(n[0], n[1]), rx: b.width / 2 + t, ry: b.height / 2 + t)
            }
        }
        var middle: CGPoint? { s.room.dots.isEmpty ? nil : CGPoint(x: s.room.dots.map(\.x).reduce(0, +) / CGFloat(s.room.dots.count), y: s.room.dots.map(\.y).reduce(0, +) / CGFloat(s.room.dots.count)) }

        // Striche; alle Verläufe sind danach bekannt
        var shapes: [Shape] = [], later: [Int: [CGPoint]] = [:]
        for (i, l) in lines.enumerated() {
            let n = values(l), c = l.color
            var out = Shape()
            switch l.kind {
            case .line, .arrow:
                let q = path(l, n, s)
                guard q.count > 1 else { break }
                if l.kind == .arrow {
                    out.inks = BoardPen.stroke(Array(q.dropLast()), width: t, color: c, dashed: l.dashed) + BoardPen.arrow(from: q[q.count - 2], to: q[q.count - 1], width: t, color: c, dashed: l.dashed, head: s.unit * 0.6)
                } else if l.double, q.count == 2 {
                    let len = max(1, hypot(q[1].x - q[0].x, q[1].y - q[0].y)), d = CGVector(dx: (q[1].y - q[0].y) / len * t * 1.5, dy: -(q[1].x - q[0].x) / len * t * 1.5)
                    for k in [CGFloat(1), -1] { out.inks += BoardPen.stroke(q.map { CGPoint(x: $0.x + d.dx * k, y: $0.y + d.dy * k) }, width: t, color: c, dashed: l.dashed) }
                } else { out.inks = BoardPen.stroke(q, width: t, color: c, dashed: l.dashed) }
                s.room.line(q, every: every)
                later[i] = q
            case .circle:
                guard n.count >= 3 else { break }
                let ring = BoardPen.ellipse(s.at(n[0], n[1]), max(2, CGFloat(n[2]) * s.k), max(2, CGFloat(n.count > 3 ? n[3] : n[2]) * s.k))
                if l.filled { out.inks.append(BoardPen.fill(ring, color: c)) }
                out.inks += BoardPen.stroke(ring, width: t, color: c, dashed: l.dashed)
                s.room.line(ring, every: every)
            case .arc:
                guard n.count >= 5 else { break }
                let p = BoardPen.ellipse(s.at(n[0], n[1]), CGFloat(n[2]) * s.k, CGFloat(n[2]) * s.k, from: CGFloat(n[3]), to: CGFloat(n[4]), steps: 40)
                out.inks = BoardPen.stroke(p, width: t, color: c, dashed: l.dashed)
                s.room.line(p, every: every)
            case .polygon:
                let v = corners(n, s)
                guard v.count > 2 else { break }
                if l.filled { out.inks.append(BoardPen.fill(v, color: c)) }
                out.inks += BoardPen.stroke(v + [v[0]], width: t, color: c, dashed: l.dashed)
                s.room.line(v + [v[0]], every: every)
            case .angle:
                guard let a = angle(n, s) else { break }
                out.inks = BoardPen.stroke(a.path, width: t, color: c ?? .gelb)
                s.room.line(a.path, every: every)
            default: break
            }
            shapes.append(out)
        }

        // Namen: Was am wenigsten ausweichen kann, wählt zuerst
        let mid = middle, unit = s.unit
        for (i, l) in lines.enumerated() {
            let n = values(l), named = names(l)
            func add(_ text: String, _ color: BoardColor?, size: CGFloat = font, inside: CGPoint? = nil, aim: BoardRoom.Disc? = nil, _ spots: @escaping (CGSize) -> [(at: CGPoint, off: CGFloat)]) {
                let b = BoardPicture.label(text, size: size).tinted(color)
                shapes[i].names.append(Label(box: b, spots: spots, inside: inside, aim: aim))
            }
            switch l.kind {
            case .circle:
                guard n.count >= 3, let name = named.first else { break }
                let c = s.at(n[0], n[1]), rx = max(2, CGFloat(n[2]) * s.k), ry = max(2, CGFloat(n.count > 3 ? n[3] : n[2]) * s.k), d = BoardRoom.Disc(center: c, rx: rx, ry: ry)
                if fit(BoardPicture.label(name, size: font), d) != nil {
                    // Gleich große Kreise tragen gleich große Namen
                    add(name, l.color, size: font * (fits[Int(rx.rounded())] ?? 1), inside: c) { within(d, $0, unit) }
                } else { add(name, l.color, aim: d) { BoardRoom.around(c, $0, rx: rx, ry: ry, gap: unit * 0.25, first: -90) } }
            case .line, .arrow:
                guard let name = named.first, let q = later[i] else { break }
                let a = q[(q.count - 1) / 2], b = q[(q.count - 1) / 2 + 1], len = max(1, hypot(b.x - a.x, b.y - a.y))
                var up = CGVector(dx: (b.y - a.y) / len, dy: -(b.x - a.x) / len)
                if up.dy > 0.01 || (abs(up.dy) <= 0.01 && up.dx > 0) { up = CGVector(dx: -up.dx, dy: -up.dy) }
                // Lieber außen als mitten in der Zeichnung
                if let mid, ((a.x + b.x) / 2 - mid.x) * up.dx + ((a.y + b.y) / 2 - mid.y) * up.dy < -s.unit * 0.5 { up = CGVector(dx: -up.dx, dy: -up.dy) }
                // Radius, Sehne: Der Name bleibt mit der Linie im Kreis
                let half = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), home = s.room.discs.first { hypot(($0.center.x - half.x) / $0.rx, ($0.center.y - half.y) / $0.ry) < 0.9 }?.center
                add(name, l.color, inside: home, aim: .init(center: half, rx: 0, ry: 0)) { w in
                    (0..<5).flatMap { ring in [CGFloat(1), -1].flatMap { side in [CGFloat(0.5), 0.3, 0.7].map { f in
                        let off = (unit * (0.32 + 0.6 * CGFloat(ring)) + abs(up.dx) * w.width / 2 + abs(up.dy) * w.height / 2) * side
                        return (CGPoint(x: a.x + (b.x - a.x) * f + up.dx * off, y: a.y + (b.y - a.y) * f + up.dy * off), CGFloat(ring) * 1.3 + (side < 0 ? 1 : 0) + (f == 0.5 ? 0 : 0.6))
                    } } }
                }
            case .polygon:
                let v = corners(n, s)
                guard v.count > 2, let first = named.first else { break }
                let m = CGPoint(x: v.map(\.x).reduce(0, +) / CGFloat(v.count), y: v.map(\.y).reduce(0, +) / CGFloat(v.count))
                if named.count == v.count {
                    for (q, name) in zip(v, named) {
                        let out = atan2(m.y - q.y, q.x - m.x) * 180 / .pi
                        add(name, l.color) { w in BoardRoom.around(q, w, rx: 0, ry: 0, gap: unit * 0.18, first: Double(out)) }
                    }
                } else { add(first, l.color) { near(m, $0, unit) } }
            case .angle:
                guard let name = named.first, let a = angle(n, s) else { break }
                add(name, l.color ?? .gelb) { _ in [0.75, 1.1, 1.6, 2.2, -0.5].enumerated().map { (k, d) in (CGPoint(x: a.o.x + cos(a.turn) * (a.r + unit * d), y: a.o.y - sin(a.turn) * (a.r + unit * d)), CGFloat(k)) } }
            case .word:
                // „wort: #o; δ-“ steht neben der benannten Form
                if let id = BoardPicture.parts(l.body)[0].firstMatch(of: /#([\p{L}\p{N}_-]+)/).map({ String($0.1).lowercased() }) {
                    if let d = s.anchors[id] { add(word(l), l.color) { BoardRoom.around(d.center, $0, rx: d.rx, ry: d.ry, gap: unit * 0.2, first: 45) } }
                    break
                }
                guard n.count >= 2 else { break }
                let c = s.at(n[0], n[1])
                add(word(l), l.color, inside: s.room.discs.first { hypot($0.center.x - c.x, $0.center.y - c.y) < min($0.rx, $0.ry) }?.center) { near(c, $0, unit) }
            default: break
            }
        }
        // Wo eine neue Linie durch einen alten Namen liefe, rückt der Name
        for i in s.labels.indices where s.labels[i].movable && s.room.hit(s.room.boxes[s.labels[i].slot], dots: dotsBefore, discs: discsBefore) {
            var l = s.labels[i]
            let old = s.room.boxes[l.slot]
            s.room.replace(l.slot, .null)
            // Er behält seine Größe; findet sich nichts Freies, bleibt er
            var spots = l.spots(old.size)
            for ring in 2..<20 {
                for step in 0..<16 {
                    let turn = CGFloat(step) * .pi / 8, far = unit * 0.55 * CGFloat(ring)
                    spots.append((CGPoint(x: old.midX + cos(turn) * far * 1.1, y: old.midY - sin(turn) * far), CGFloat(ring)))
                }
            }
            let spot = spots.first { p in
                s.room.cost(CGRect(x: p.at.x - old.width / 2, y: p.at.y - old.height / 2, width: old.width, height: old.height), inside: l.inside) <= 1.5
            }?.at
            let to = spot ?? CGPoint(x: old.midX, y: old.midY)
            s.room.replace(l.slot, CGRect(x: to.x - old.width / 2, y: to.y - old.height / 2, width: old.width, height: old.height))
            if spot != nil { s.moves.append((l.range, CGVector(dx: to.x - old.midX, dy: to.y - old.midY))) }
            l.inside = nil
            s.labels[i] = l
        }

        // Erst die Namen in Kreisen, dann der Rest; die Züge behalten die Reihenfolge der Formen
        var written: [(shape: Int, label: Label, inks: [BoardInk])] = []
        for i in shapes.indices.sorted(by: { (shapes[$0].names.first?.inside == nil ? 1 : 0, $0) < (shapes[$1].names.first?.inside == nil ? 1 : 0, $1) }) {
            for var n in shapes[i].names {
                guard let p = settle(n, &s) else { continue }
                n.slot = s.room.boxes.count; n.movable = p.lead.isEmpty
                s.room.box(CGRect(x: p.at.x - p.box.width / 2, y: p.at.y - p.box.height / 2, width: p.box.width, height: p.box.height))
                written.append((i, n, BoardPicture.put(p.box, center: p.at) + p.lead))
            }
        }
        var out: [BoardInk] = []
        for i in shapes.indices {
            out += shapes[i].inks
            for var w in written where w.shape == i {
                w.label.range = (s.count + out.count)..<(s.count + out.count + w.inks.count)
                s.labels.append(w.label); out += w.inks
            }
        }
        if !news.isEmpty {
            // Legende unter der Zeichnung; wächst die Zeichnung nach unten, rückt sie mit
            let dot = unit * 0.32, low = max(s.framed ? s.size.height : 0, s.room.dots.map(\.y).max() ?? 0, s.room.boxes.filter { !$0.isNull }.map(\.maxY).max() ?? 0)
            let left = s.framed ? 0 : s.room.dots.map(\.x).min() ?? 0, right = s.framed ? s.size.width : s.room.dots.map(\.x).max() ?? 0
            var row = BoardBox()
            for e in news {
                var one = BoardPicture.label(e.name, size: font).tinted(e.color)
                let up = one.up
                one.inks = one.inks.map { $0.moved(dot * 2.8, 0) } + BoardPen.stroke(BoardPen.ellipse(CGPoint(x: dot, y: -up / 2), dot, dot, steps: 30), width: t, color: e.color)
                one.width += dot * 2.8
                row.append(one, gap: row.width > 0 ? unit * 1.1 : 0)
            }
            if row.width > s.size.width { row = row.scaled(s.size.width / row.width) }
            let c = CGPoint(x: (left + right) / 2, y: low + unit * 0.7 + row.height / 2)
            let inks = BoardPicture.put(row, center: c)
            s.room.box(CGRect(x: c.x - row.width / 2, y: c.y - row.height / 2, width: row.width, height: row.height))
            s.labels.append(Label(box: row, spots: { _ in (0..<30).map { (CGPoint(x: c.x, y: c.y + CGFloat($0) * unit * 0.6), CGFloat($0) * 0.1) } }, inside: nil, range: (s.count + out.count)..<(s.count + out.count + inks.count), slot: s.room.boxes.count - 1))
            out += inks
        }
        return out
    }

    /// So stark muss ein Name schrumpfen, um in den Kreis zu passen (nil = würde unleserlich).
    private static func fit(_ b: BoardBox, _ d: BoardRoom.Disc) -> CGFloat? {
        let q = 0.86 / max(0.01, hypot(b.width / 2 / d.rx, b.height / 2 / d.ry))
        return q < 0.55 ? nil : min(1, q)
    }
    /// Plätze im Kreis: Mitte; läuft dort eine Linie durch, knapp daneben, erst dann am Rand.
    private static func within(_ d: BoardRoom.Disc, _ w: CGSize, _ unit: CGFloat) -> [(at: CGPoint, off: CGFloat)] {
        var out: [(at: CGPoint, off: CGFloat)] = [(d.center, 0)]
        let step = w.height / 2 + unit * 0.25, x = max(0, d.rx * 0.86 - w.width / 2), y = max(0, d.ry * 0.8 - w.height / 2)
        if step + w.height / 2 < d.ry { for k in [-step, step] { out.append((CGPoint(x: d.center.x, y: d.center.y + k), 0.5)) } }
        for k in [CGVector(dx: 0, dy: -y), CGVector(dx: 0, dy: y), CGVector(dx: -x, dy: 0), CGVector(dx: x, dy: 0)] where hypot(k.dx, k.dy) > 2 {
            out.append((CGPoint(x: d.center.x + k.dx, y: d.center.y + k.dy), 1))
        }
        return out
    }
    private static func near(_ c: CGPoint, _ size: CGSize, _ unit: CGFloat) -> [(at: CGPoint, off: CGFloat)] {
        [(c, 0)] + (1...4).flatMap { ring in [90, -90, 0, 180, 45, 135, -45, -135].map { a in
            let r = Double(a) * .pi / 180, d = unit * 0.5 * CGFloat(ring)
            return (CGPoint(x: c.x + cos(r) * d * 1.4, y: c.y - sin(r) * d), 0.8 + CGFloat(ring))
        } }
    }
    static func word(_ l: BoardLine) -> String {
        let p = BoardPicture.parts(l.body)
        return p.dropFirst().first { !$0.isEmpty } ?? p[0].replacingOccurrences(of: #"^[\d\s.,-]+"#, with: "", options: .regularExpression)
    }
    private static func corners(_ n: [Double], _ s: Sheet) -> [CGPoint] {
        guard n.count >= 4 else { return [] }
        let v = stride(from: 0, to: n.count - 1, by: 2).map { s.at(n[$0], n[$0 + 1]) }
        // Zwei Ecken: gemeint ist ein Rechteck
        return v.count == 2 ? [v[0], CGPoint(x: v[1].x, y: v[0].y), v[1], CGPoint(x: v[0].x, y: v[1].y)] : v
    }
    private static func angle(_ n: [Double], _ s: Sheet) -> (o: CGPoint, r: CGFloat, turn: CGFloat, path: [CGPoint])? {
        guard n.count >= 6 else { return nil }
        let o = s.at(n[0], n[1]), a = s.at(n[2], n[3]), b = s.at(n[4], n[5])
        var from = atan2(o.y - a.y, a.x - o.x) * 180 / .pi, to = atan2(o.y - b.y, b.x - o.x) * 180 / .pi
        if to - from > 180 { from += 360 } else if from - to > 180 { to += 360 }
        let r = min(s.unit * 1.7, min(hypot(a.x - o.x, a.y - o.y), hypot(b.x - o.x, b.y - o.y)) * 0.5), m = (from + to) / 2 * .pi / 180
        guard abs(abs(from - to) - 90) < 1.2 else { return (o, r, m, BoardPen.ellipse(o, r, r, from: from, to: to, steps: 24)) }
        // Rechter Winkel: kleines Quadrat
        let q = r * 0.6, u = CGPoint(x: cos(from * .pi / 180) * q, y: -sin(from * .pi / 180) * q), w = CGPoint(x: cos(to * .pi / 180) * q, y: -sin(to * .pi / 180) * q)
        return (o, r, m, [CGPoint(x: o.x + u.x, y: o.y + u.y), CGPoint(x: o.x + u.x + w.x, y: o.y + u.y + w.y), CGPoint(x: o.x + w.x, y: o.y + w.y)])
    }

    /// Verlauf einer Linie: Zahlenpaare oder Namen („#na #cl“). Sie endet am Rand der Kreise, die sie verbindet.
    private static func path(_ l: BoardLine, _ n: [Double], _ s: Sheet) -> [CGPoint] {
        let head = BoardPicture.parts(l.body)[0]
        var p: [(at: CGPoint, disc: BoardRoom.Disc?)] = []
        if head.contains("#") {
            var x: Double?
            for m in head.matches(of: /#([\p{L}\p{N}_-]*[\p{L}\p{N}_])|(-?\d+(?:\.\d+)?)/) {
                if let id = m.1 {
                    guard let d = s.anchors[id.lowercased()] else { return [] }
                    p.append((d.center, d))
                } else if let v = m.2.flatMap({ Double($0) }) { if let a = x { p.append((s.at(a, v), nil)); x = nil } else { x = v } }
            }
        } else {
            guard n.count >= 4 else { return [] }
            p = stride(from: 0, to: n.count - 1, by: 2).map { (s.at(n[$0], n[$0 + 1]), nil) }
        }
        guard p.count > 1 else { return [] }
        /// Ende bei `a`, von `b` her kommend, an den Kreisrand legen.
        func trim(_ a: (at: CGPoint, disc: BoardRoom.Disc?), _ b: CGPoint) -> CGPoint {
            func inside(_ d: BoardRoom.Disc, _ q: CGPoint) -> CGFloat { hypot((q.x - d.center.x) / d.rx, (q.y - d.center.y) / d.ry) }
            // Mit Zahlen angegeben: nur, wenn es knapp im Kreis liegt; vom Mittelpunkt aus ist ein Radius gemeint, außer dort steht der Name
            guard let d = a.disc ?? s.room.discs.first(where: { inside($0, a.at) < 0.97 && (inside($0, a.at) > 0.25 || $0.named) && inside($0, b) > 1.15 }) else { return a.at }
            var lo: CGFloat = 0, hi: CGFloat = 1
            guard inside(d, b) > 1 else { return a.at }
            for _ in 0..<24 { let f = (lo + hi) / 2; if inside(d, CGPoint(x: a.at.x + (b.x - a.at.x) * f, y: a.at.y + (b.y - a.at.y) * f)) < 1 { lo = f } else { hi = f } }
            let gap = s.unit * 0.12 / max(1, hypot(b.x - a.at.x, b.y - a.at.y)), f = min(1, hi + gap)
            return CGPoint(x: a.at.x + (b.x - a.at.x) * f, y: a.at.y + (b.y - a.at.y) * f)
        }
        var q = p.map(\.at)
        q[0] = trim(p[0], p[1].at)
        q[q.count - 1] = trim(p[p.count - 1], p[p.count - 2].at)
        guard q.count == 2 else { return q }
        // Liegt ein fremder beschrifteter Kreis im Weg, geht es im Bogen um ihn herum
        func holds(_ d: BoardRoom.Disc, _ v: CGPoint, _ f: CGFloat = 1) -> Bool { hypot((v.x - d.center.x) / d.rx, (v.y - d.center.y) / d.ry) < f }
        let others = s.room.discs.filter { d in d.named && !holds(d, p[0].at, 1.05) && !holds(d, p[1].at, 1.05) && !holds(d, q[0]) && !holds(d, q[1]) }
        func clear(_ c: [CGPoint], _ air: CGFloat) -> Bool { !others.contains { d in c.contains { holds(d, $0, air) } } }
        let straight = (0...40).map { i -> CGPoint in let f = CGFloat(i) / 40; return CGPoint(x: q[0].x + (q[1].x - q[0].x) * f, y: q[0].y + (q[1].y - q[0].y) * f) }
        guard !clear(straight, 0.98) else { return q }
        let a = p[0].at, b = p[1].at, len = max(1, hypot(b.x - a.x, b.y - a.y)), side = CGVector(dx: (b.y - a.y) / len, dy: -(b.x - a.x) / len)
        var spare: [CGPoint]?
        for bend in 1...14 {
            for sign in [CGFloat(1), -1] {
                let off = s.unit * 0.7 * CGFloat(bend) * sign, m = CGPoint(x: (a.x + b.x) / 2 + side.dx * off, y: (a.y + b.y) / 2 + side.dy * off)
                var c = (0...60).map { i -> CGPoint in
                    let f = CGFloat(i) / 60, u = 1 - f
                    return CGPoint(x: u * u * a.x + 2 * u * f * m.x + f * f * b.x, y: u * u * a.y + 2 * u * f * m.y + f * f * b.y)
                }
                // An den Rändern der verbundenen Kreise anfangen und aufhören
                for e in p { if let d = e.disc { c.removeAll { holds(d, $0, 1.04) } } }
                guard c.count > 6, clear(c, 1.12) else { continue }
                // Das letzte Stück bleibt lang genug für die Pfeilspitze
                let end = c[c.count - 1]
                c.removeLast()
                while c.count > 2, hypot(c[c.count - 1].x - end.x, c[c.count - 1].y - end.y) < s.unit * 0.9 { c.removeLast() }
                c.append(end)
                if s.room.limit.map({ box in c.allSatisfy { box.contains($0) } }) ?? true { return c }
                spare = spare ?? c
            }
        }
        return spare ?? q
    }

    // MARK: Gitter

    /// „4x3; Na+ gelb; Cl- gruen“ oder räumlich „3x3x3; …“: Sorten wechseln sich ab, immer vollständig, mit Verbindungen und Legende.
    static func lattice(_ l: BoardLine, width: CGFloat, height: CGFloat, unit: CGFloat) -> (inks: [BoardInk], size: CGSize)? {
        let p = BoardPicture.parts(l.body), n = p[0].matches(of: /\d+/).compactMap { Int($0.0) }
        guard n.count >= 2, n[0] > 0, n[1] > 0 else { return nil }
        let nx = min(n[0], 9), ny = min(n[1], 7), nz = min(n.count > 2 ? max(1, n[2]) : 1, 4), spare: [BoardColor] = [.gelb, .gruen, .rosa, .blau]
        var kinds: [(name: String, color: BoardColor?, size: CGFloat)] = p.dropFirst().filter { !$0.isEmpty }.prefix(4).enumerated().map { i, s in
            var name: [String] = [], color: BoardColor?, size: CGFloat = 1
            for w in s.split(separator: " ").map(String.init) {
                if let c = BoardScript.color(w) { color = c } else if ["klein", "small"].contains(w.lowercased()) { size = 0.75 } else if ["groß", "gross", "big", "large"].contains(w.lowercased()) { size = 1.2 } else { name.append(w) }
            }
            return (name.joined(separator: " "), color ?? spare[i % spare.count], size)
        }
        if kinds.isEmpty { kinds = [("", l.color, 1)] }
        let legend = kinds.contains { !$0.name.isEmpty }, foot = legend ? unit * 1.9 : 0, lean = CGVector(dx: 0.42, dy: 0.34)
        let across = CGFloat(nx - 1) + lean.dx * CGFloat(nz - 1) + 0.8, tall = CGFloat(ny - 1) + lean.dy * CGFloat(nz - 1) + 0.8
        let a = min(width / across, (height - foot) / tall), r = a * (nz > 1 ? 0.22 : 0.3), t = unit * 0.1
        func at(_ x: Int, _ y: Int, _ z: Int) -> CGPoint { CGPoint(x: a * (0.4 + CGFloat(x) + lean.dx * CGFloat(z)), y: a * (0.4 + CGFloat(ny - 1 - y) + lean.dy * CGFloat(nz - 1 - z))) }
        func kind(_ x: Int, _ y: Int, _ z: Int) -> (name: String, color: BoardColor?, size: CGFloat) { kinds[(x + y + z) % kinds.count] }
        func light(_ z: Int) -> CGFloat { nz == 1 ? 1 : 1 - 0.55 * CGFloat(z) / CGFloat(nz - 1) }
        // z = 0 ist vorn. Was dahinter liegt, wird von den vorderen Kugeln verdeckt
        var balls: [(c: CGPoint, r: CGFloat, z: Int)] = []
        for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { balls.append((at(x, y, z), r * kind(x, y, z).size, z)) } } }
        func visible(_ q: [CGPoint], _ hides: ((c: CGPoint, r: CGFloat, z: Int)) -> Bool) -> [[CGPoint]] {
            let front = balls.filter(hides)
            var runs: [[CGPoint]] = [[]]
            for v in q { if front.contains(where: { hypot(v.x - $0.c.x, v.y - $0.c.y) < $0.r + t * 0.6 }) { if !runs[runs.count - 1].isEmpty { runs.append([]) } } else { runs[runs.count - 1].append(v) } }
            return runs.filter { $0.count > 1 }
        }
        func bond(_ p: CGPoint, _ q: CGPoint, _ z: Int) -> [BoardInk] {
            let line = (0...60).map { i in let f = CGFloat(i) / 60; return CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f) }
            return visible(line) { $0.z <= z }.flatMap { BoardPen.stroke($0, width: t * 0.8, light: 0.5 * light(z), speed: 1500, piece: 60) }
        }
        let own = kinds.compactMap { k -> CGFloat? in k.name.isEmpty ? 1 : fit(BoardPicture.label(k.name, size: unit * 0.92), .init(center: .zero, rx: r * k.size, ry: r * k.size)) }.min(), tight = own.map { $0 * (kinds.count == kinds.filter { $0.name.isEmpty || fit(BoardPicture.label($0.name, size: unit * 0.92), .init(center: .zero, rx: r * $0.size, ry: r * $0.size)) != nil }.count ? 1 : 0) } ?? 0
        var out: [BoardInk] = []
        for z in (0..<nz).reversed() {
            for y in 0..<ny { for x in 0..<nx {
                let c = at(x, y, z), k = kind(x, y, z)
                if x + 1 < nx { out += bond(c, at(x + 1, y, z), z) }
                if y + 1 < ny { out += bond(c, at(x, y + 1, z), z) }
                if z + 1 < nz { out += bond(c, at(x, y, z + 1), z + 1) }
                let ring = visible(BoardPen.ellipse(c, r * k.size, r * k.size, steps: 60)) { $0.z < z }
                for q in ring { out += BoardPen.stroke(q, width: t * 1.15, color: k.color, light: light(z), speed: 1500, piece: 40) }
                if z == 0, tight > 0, !k.name.isEmpty { out += BoardPicture.put(BoardPicture.label(k.name, size: unit * 0.92 * tight).tinted(k.color), center: c) }
            } }
        }
        let size = CGSize(width: a * across, height: a * tall + foot)
        if legend {
            let items = kinds.filter { !$0.name.isEmpty }.map { ($0, BoardPicture.label($0.name, size: unit * 0.92).tinted($0.color)) }, dot = unit * 0.34
            var x = size.width / 2 - (items.reduce(0) { $0 + $1.1.width + dot * 3 } + unit * 1.4 * CGFloat(items.count - 1)) / 2
            for (k, b) in items {
                let y = size.height - unit * 0.6
                out += BoardPen.stroke(BoardPen.ellipse(CGPoint(x: x + dot, y: y), dot, dot, steps: 30), width: t, color: k.color) + BoardPicture.put(b, center: CGPoint(x: x + dot * 3 + b.width / 2, y: y))
                x += dot * 3 + b.width + unit * 1.4
            }
        }
        return (out, size)
    }
}
