import Observation
import SwiftUI
import simd

/// Die Tafel im Schwarm: Er öffnet sich zu einem Ring, ein Trupp fliegt voraus und setzt Schrift, Formeln und Zeichnungen Punkt für Punkt.
/// Gefüttert wird sie von der Sprachausgabe, genau an der Stelle, an der OSKAR darüber spricht; gezeichnet wird sie in `SwarmView`.
@MainActor
@Observable
final class SwarmBoard {
    static let shared = SwarmBoard()

    private(set) var isOpen = false
    /// Was gerade daransteht (für Vorlesehilfen und das Modell).
    private(set) var lines: [BoardLine] = []

    /// Freie Fläche auf dem Bildschirm (meldet die Ansicht), gleiches Koordinatensystem wie `SwarmSignal.canvas`.
    @ObservationIgnored var frame = CGRect.zero

    // MARK: Inhalt

    private enum Role { case title, text, picture }
    private final class Item {
        let id: Int, role: Role
        var name: String?
        var inks: [BoardInk]
        /// Sein Platzbedarf in eigenen Koordinaten; eine Zeichnung wächst mit dem, was dazukommt.
        private(set) var bounds: CGRect
        var size: CGSize { bounds.size }
        var grains: [[SIMD2<Float>]] = []
        /// Beginn je Zug (nil = noch nicht dran), Bild je Zug, Ort des Trupps beim Beginn.
        var start: [Double?], images: [CGImage?], from: [CGPoint]
        var area = CGRect.zero
        var axes: BoardPicture.Axes?
        var sheet: BoardDrawing.Sheet?
        /// Alles Fertige als ein Bild: umfasst die ersten `merged` Züge.
        var image: CGImage?, imageArea = CGRect.zero, merged = 0, merging = false, tone: Persona.RGB?
        var place = SIMD3<Double>(0, 0, 1), speed = SIMD3<Double>(repeating: 0), goal: SIMD3<Double>?
        var dying: Double?
        /// Spalte (Reihenfolge von links nach rechts) und ob es neben dem Vorigen steht.
        var column = 0.0, beside = false

        init(id: Int, role: Role, name: String?, inks: [BoardInk], size: CGSize) {
            self.id = id; self.role = role; self.name = name; bounds = CGRect(origin: .zero, size: size)
            self.inks = []; start = []; images = []; from = []
            add(inks)
        }
        func add(_ more: [BoardInk]) {
            inks += more
            grains += more.map { _ in [] }; start += more.map { _ in nil }; images += more.map { _ in nil }; from += more.map { _ in .zero }
            area = inks.reduce(sheet == nil ? bounds : .null) { $0.union($1.box) }.insetBy(dx: -9, dy: -9)
            guard sheet != nil, !inks.isEmpty else { return }
            // Nur das Gezeichnete zählt, nicht das leere Blatt darum. Was schon steht, bleibt dabei an seinem Ort
            let now = area.insetBy(dx: 9, dy: 9)
            place.x += Double(now.minX - bounds.minX) * place.z; place.y += Double(now.minY - bounds.minY) * place.z
            bounds = now
        }
        /// Schon Geschriebenes rückt zur Seite.
        func move(_ range: Range<Int>, _ d: CGVector) {
            for n in range where inks.indices.contains(n) {
                inks[n] = inks[n].moved(d.dx, d.dy)
                grains[n] = grains[n].map { $0 + SIMD2(Float(d.dx), Float(d.dy)) }
            }
            // Das zusammengelegte Bild stimmt nicht mehr, es entsteht neu
            image = nil; merged = 0; images = images.map { _ in nil }
        }
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: place.x + (p.x - bounds.minX) * place.z, y: place.y + (p.y - bounds.minY) * place.z) }
        func at(_ p: SIMD2<Float>) -> CGPoint { at(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))) }
        func rect(_ r: CGRect) -> CGRect { CGRect(origin: at(r.origin), size: CGSize(width: r.width * place.z, height: r.height * place.z)) }
    }

    @ObservationIgnored private var items: [Item] = []
    @ObservationIgnored private var waiting: [BoardLine] = []
    @ObservationIgnored private var newTurn = false
    @ObservationIgnored private var counter = 0
    /// Was noch zu schreiben ist, der Reihe nach.
    @ObservationIgnored private var queue: [(item: Item, ink: Int)] = []
    @ObservationIgnored private var progress = 0.0
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var touched = 0.0
    @ObservationIgnored private var opened = 0.0
    /// Schriftgröße dieser Tafel, festgelegt beim ersten Strich.
    @ObservationIgnored private var unit: CGFloat = 0
    @ObservationIgnored private var last: [BoardLine] = []
    @ObservationIgnored private var region = CGRect.zero
    @ObservationIgnored private var pen: CGPoint?
    @ObservationIgnored private var base = Persona.RGB.oskar
    @ObservationIgnored private var glints: [(item: Item, ink: Int, grain: Int, born: Double, life: Double)] = []
    @ObservationIgnored private var playing: Task<Void, Never>?

    /// Nach so langer Ruhe löst sie sich von selbst auf.
    private static let patience = 300.0

    // MARK: Bedienung

    /// Schreibt Zeilen an – öffnet die Tafel, falls nötig. Solange ein Werk offen ist, bleibt sie zu.
    func write(_ new: [BoardLine]) {
        guard Prefs.swarmBoard, !new.isEmpty, !CreationStage.shared.isOpen else { return }
        for l in new {
            if l.kind == .hide { close(); continue }
            // Eine Überschrift je Thema: Zwischentitel für einzelne Schritte lässt er weg, erst mit der nächsten Frage beginnt ein neues Blatt
            if l.kind == .title, lines.contains(where: { $0.kind == .title }) {
                guard newTurn else { continue }
                lines = []; waiting.append(BoardLine(kind: .wipe))
            }
            newTurn = false
            if l.kind == .wipe { lines = [] } else { lines.append(l) }
            waiting.append(l)
        }
        if waiting.count > 200 { waiting.removeFirst(waiting.count - 200) }
        if !isOpen, waiting.contains(where: { $0.kind != .wipe }) {
            touched = clock; opened = clock
            withAnimation(.easeInOut(duration: 0.5)) { isOpen = true }
        }
    }

    /// Neue Frage des Nutzers.
    func beginTurn() { newTurn = true }

    func close() {
        playing?.cancel()
        guard isOpen else { return }
        if !lines.isEmpty { last = lines }
        waiting = []; lines = []
        wipe()
        withAnimation(.easeInOut(duration: 0.5)) { isOpen = false }
    }

    /// Die zuletzt geschlossene Tafel noch einmal schreiben.
    func reopen() -> Bool {
        guard !isOpen, !last.isEmpty else { return isOpen }
        write(last)
        return isOpen
    }

    /// Antwort ohne Stimme: Die Blöcke folgen einander im Lesetempo.
    func play(_ answer: String) {
        let steps = BoardScript.steps(answer)
        guard !steps.isEmpty else { return }
        playing?.cancel()
        playing = Task { [weak self] in
            for (i, s) in steps.enumerated() {
                if i > 0 {
                    try? await Task.sleep(for: .seconds(min(7, 0.6 + Double(EmotionText(s.text).plain.count) / 17)))
                    while !Task.isCancelled, let self, self.isOpen, !self.queue.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
                }
                guard !Task.isCancelled else { return }
                self?.write(s.lines)
            }
        }
    }

    private func wipe() {
        for i in items where i.dying == nil { i.dying = clock }
        queue = []; progress = 0; unit = 0; glints = []
    }

    // MARK: Zeilen setzen

    /// Freier Raum für den Inhalt: Der Ring braucht außen Platz, in den Ecken am meisten.
    private var sheet: CGRect { region.insetBy(dx: region.width * 0.085, dy: region.height * 0.1) }
    private var wide: Bool { region.width > region.height * 1.15 && region.width > 540 }
    private var column: CGFloat { wide ? sheet.width * 0.5 : sheet.width }
    private var picture: CGSize {
        let w = wide ? sheet.width * 0.42 : sheet.width
        return CGSize(width: w, height: min(w * 0.78, sheet.height * (wide ? 0.72 : 0.42)))
    }

    private func add(_ role: Role, _ l: BoardLine, _ inks: [BoardInk], _ size: CGSize) -> Item? {
        guard !inks.isEmpty else { return nil }
        counter += 1
        let i = Item(id: counter, role: role, name: l.id, inks: inks, size: size)
        items.append(i)
        settle(i, l.place)
        queue += inks.indices.map { (i, $0) }
        arrange()
        return i
    }
    private func extend(_ i: Item, _ inks: [BoardInk]) {
        let first = i.inks.count
        i.add(inks)
        queue += inks.indices.map { (i, first + $0) }
    }
    private func add(_ role: Role, _ l: BoardLine, _ b: BoardBox) {
        let b = b.tinted(l.color)
        _ = add(role, l, b.inks.map { $0.moved(0, b.up) }, CGSize(width: b.width, height: b.height))
    }
    private func latest(_ name: String?, where ok: (Item) -> Bool = { _ in true }) -> Item? {
        let live = items.filter { $0.dying == nil }
        return name.flatMap { n in live.last { $0.name == n && ok($0) } } ?? live.last(where: ok)
    }

    private func set(_ l: BoardLine, plots: [BoardLine]) {
        if unit == 0 { unit = max(16, min(30, min(region.width, region.height * 1.6) / 30)) }
        switch l.kind {
        case .wipe: wipe()
        case .hide: break
        case .title: add(.title, l, BoardMath.paragraph(l.body, face: .title, size: unit * 1.5, width: sheet.width, centered: true))
        case .text: add(.text, l, BoardMath.paragraph(l.body, size: unit, width: column))
        case .formula:
            // Ein Satz ist keine Formel („Elektronegativität: O 3,44“) und würde ohne Wortabstände gesetzt
            if !l.body.contains(where: { "\\=^_".contains($0) }), l.body.range(of: #"\p{L}{5,}"#, options: .regularExpression) != nil { var t = l; t.kind = .text; return set(t, plots: []) }
            if BoardMath.sentence(l.body) { var t = l; t.kind = .text; return set(t, plots: []) }
            // Ohne TeX-Befehle sind mehrere Leerzeichen als Abstand gemeint
            let body = l.body.contains("\\") ? l.body : l.body.replacingOccurrences(of: #"\s{2,}"#, with: #"\\quad "#, options: .regularExpression)
            var b = BoardMath.formula(body, size: unit * 1.3)
            if b.width > column { b = b.scaled(column / b.width) }
            add(.text, l, b)
        case .graph:
            guard let g = BoardPicture.read(l) else { return add(.text, l, BoardMath.formula(l.body, size: unit * 1.3)) }
            // Weitere Kurven desselben Blocks bestimmen den Ausschnitt mit
            var a = BoardPicture.axes([g.plot] + plots.compactMap { BoardPicture.read($0)?.plot }, x: g.x, y: g.y, size: picture, unit: unit * 0.9)
            let grid = BoardPicture.grid(&a, [g.plot] + plots.compactMap { BoardPicture.read($0)?.plot }), curve = BoardPicture.curve(g.plot, &a)
            add(.picture, l, grid + curve, picture)?.axes = a
        case .also:
            guard let i = latest(nil, where: { $0.axes != nil }), var a = i.axes, let g = BoardPicture.read(l) else {
                if BoardPicture.read(l) != nil { var g = l; g.kind = .graph; set(g, plots: []) }
                return
            }
            let c = BoardPicture.curve(g.plot, &a)
            i.axes = a; extend(i, c)
        case .point, .tangent, .area:
            guard let i = latest(nil, where: { $0.axes != nil }), var a = i.axes else { return }
            let inks = l.kind == .point ? BoardPicture.point(l, &a) : l.kind == .tangent ? BoardPicture.tangent(l, &a) : BoardPicture.area(l, a)
            i.axes = a; extend(i, inks)
        case .picture:
            let named = l.body.contains(where: { $0.isLetter && $0 != "x" })
            var s = BoardDrawing.Sheet(l.body, width: picture.width, height: picture.height * 1.15, unit: unit * (named ? 0.82 : 0.95))
            let inks = named ? BoardDrawing.open(&s, caption: l.body) : []
            // Leeres Blatt: wird erst mit dem ersten Strich sichtbar, ein Teilbild sofort
            sheet(l, s, inks)
        case .line, .arrow, .circle, .polygon, .arc, .angle, .word: draw([l])
        case .bars:
            guard let b = BoardPicture.bars(l, width: picture.width, height: picture.height, unit: unit) else { return }
            _ = add(.picture, l, b.inks, b.size)
        case .lattice:
            if let i = items.last(where: { $0.dying == nil }), var s = i.sheet, s.framed, s.fresh {
                // Gehört in das gerade begonnene Teilbild
                guard let b = BoardDrawing.lattice(l, width: s.size.width * 0.88, height: s.size.height * 0.86, unit: s.unit) else { return }
                let at = CGPoint(x: (s.size.width - b.size.width) / 2, y: (s.size.height - b.size.height) / 2)
                s.fresh = false; s.room.box(CGRect(origin: at, size: b.size)); i.sheet = s
                extend(i, b.inks.map { $0.moved(at.x, at.y) })
                break
            }
            guard let b = BoardDrawing.lattice(l, width: picture.width, height: picture.height * 1.15, unit: unit) else { return }
            _ = add(.picture, l, b.inks, b.size)
        case .flow:
            guard let b = BoardPicture.flow(l, width: sheet.width, unit: unit) else { return }
            _ = add(.picture, l, b.inks, b.size)
        case .mark:
            // Ein benannter Teil einer Zeichnung bekommt einen Ring, alles andere einen Rahmen
            if let id = l.id, !items.contains(where: { $0.dying == nil && $0.name == id }), let i = items.last(where: { $0.dying == nil && $0.sheet?.anchors[id] != nil }), let d = i.sheet?.anchors[id] {
                extend(i, BoardPen.stroke(BoardPen.ellipse(d.center, d.rx + unit * 0.3, d.ry + unit * 0.3), width: unit * 0.12, color: l.color ?? .gelb))
                break
            }
            guard let i = latest(l.id) else { return }
            let r = i.bounds.insetBy(dx: -unit * 0.4, dy: -unit * 0.28)
            extend(i, BoardPen.stroke(BoardPen.frame(r, corner: unit * 0.5), width: unit * 0.1, color: l.color ?? .gelb, speed: 900))
        case .erase:
            guard let id = l.id, let i = latest(nil, where: { $0.name == id }) else { return }
            i.dying = clock
            queue.removeAll { $0.item === i }
        }
        arrange()
    }

    @discardableResult
    private func sheet(_ l: BoardLine, _ s: BoardDrawing.Sheet, _ inks: [BoardInk]) -> Item {
        counter += 1
        let i = Item(id: counter, role: .picture, name: l.id, inks: [], size: s.size)
        i.sheet = s
        items.append(i)
        settle(i, l.place)
        if !inks.isEmpty { extend(i, inks) }
        return i
    }

    /// Formen eines Blocks gemeinsam zeichnen: So wissen die Namen, was noch kommt, und weichen aus.
    private func draw(_ shapes: [BoardLine]) {
        func live() -> [Item] { items.filter { $0.dying == nil && $0.sheet != nil } }
        let split = BoardDrawing.panels(shapes, known: live().contains { $0.sheet?.region != nil })
        for p in split.panels {
            var s = BoardDrawing.Sheet(region: p.region, width: picture.width, height: picture.height * 1.15, unit: unit * 0.82)
            let frame = BoardDrawing.open(&s, caption: p.caption)
            draw(p.lines, on: sheet(BoardLine(kind: .picture), s, frame))
        }
        // Der Rest geht dorthin, wo seine #Namen oder Koordinaten liegen
        var run: [BoardLine] = [], target: Item?
        for l in split.rest {
            let ids = BoardDrawing.ids(l), c = BoardDrawing.center(l)
            var to = live().last { i in ids.contains { i.sheet!.anchors[$0] != nil } } ?? c.flatMap { c in live().last { $0.sheet!.region?.contains(c) == true } }
            if to == nil {
                if let last = live().last, last.sheet!.region == nil { to = last }
                // Außerhalb aller Teilbilder: Pfeile dazwischen entfallen, neue Formen bekommen ein eigenes Blatt
                else if !live().isEmpty, [.line, .arrow, .word, .arc, .angle].contains(l.kind) { continue }
                else { to = sheet(BoardLine(kind: .picture, place: shapes.first?.place), BoardDrawing.Sheet("", width: picture.width, height: picture.height * 1.15, unit: unit * 0.95), []) }
            }
            if to !== target { if let target { draw(run, on: target) }; run = []; target = to }
            run.append(l)
        }
        if let target { draw(run, on: target) }
        arrange()
    }
    private func draw(_ shapes: [BoardLine], on i: Item) {
        guard !shapes.isEmpty, var s = i.sheet else { return }
        s.count = i.inks.count
        let inks = BoardDrawing.draw(shapes, &s)
        for m in s.moves { i.move(m.range, m.by) }
        i.sheet = s
        extend(i, inks)
    }

    // MARK: Aufteilung

    private struct Column { var rows: [[Item]] = []; var width: CGFloat = 0, height: CGFloat = 0, pictures = true }
    private struct Plan { var titles: [Item] = [], bands: [Item] = [], columns: [Column] = [], head: CGFloat = 0, between: CGFloat = 0, k: CGFloat = 1 }
    private var gap: CGFloat { unit * 0.75 }
    private var aside: CGFloat { unit * 1.6 }
    private func high(_ c: [Item]) -> CGFloat { c.reduce(0) { $0 + $1.size.height } + gap * CGFloat(max(0, c.count - 1)) }
    private func broad(_ row: [Item]) -> CGFloat { row.reduce(0) { $0 + $1.size.width } + aside * CGFloat(max(0, row.count - 1)) }

    /// Spalte für etwas Neues. Schreibt untereinander weiter, solange das groß bleibt; sonst beginnt rechts daneben eine neue Spalte, wie an einer
    /// echten Tafel. Was schon steht, behält seine Spalte. Bilder kommen rechts neben den Text.
    private func settle(_ i: Item, _ place: BoardLine.Place?) {
        let before = items.last { $0 !== i && $0.dying == nil && $0.role != .title }
        switch place {
        case .left: i.column = 0
        // „mitte“ ist nur zwischen links und rechts eine eigene Spalte; sonst meint das Modell bloß „mittig“, und alles stünde untereinander
        case .middle where items.contains { $0 !== i && $0.dying == nil && $0.column == 2 }: i.column = 1
        case .right: i.column = 2
        case .beside where before != nil: i.column = before!.column; i.beside = true
        default:
            guard i.role != .title else { return }
            i.column = items.last { $0 !== i && $0.dying == nil && $0.role == i.role }?.column ?? (i.role == .picture ? max(1.5, (before?.column ?? 0) + 0.1) : 0)
            guard wide, i.size.height > 0, region.width > 60 else { return }
            let live = items.filter { $0.dying == nil && (!$0.inks.isEmpty || $0 === i) }, here = plan(live).k
            guard here < 1.2 else { return }
            var old = i.column
            let all = Set(live.filter { $0 !== i && $0.role != .title }.map(\.column)).sorted()
            if i.role == .picture {
                // Mehrere Bilder bleiben beisammen und ordnen sich als Raster
                if live.contains(where: { $0 !== i && $0.role == .picture }) { return }
                // Würde mit eigener Spalte alles klein, rückt das Bild unter eine kurze Textspalte
                var best = here * 1.08
                for c in all where c != old { i.column = c; let k = plan(live).k; if k > best { best = k; old = c } }
                i.column = old
                return
            }
            // Gleich rechts daneben, vor der nächsten schon benutzten Spalte
            i.column = all.first { $0 > old }.map { (old + $0) / 2 } ?? old + 0.4
            if all.count > 3 || plan(live).k < here * 1.04 { i.column = old }
        }
    }

    private func plan(_ live: [Item]) -> Plan {
        var p = Plan()
        let area = sheet
        p.titles = live.filter { $0.role == .title }
        let rest = live.filter { $0.role != .title }
        // Breites wie ein Ablauf geht über die ganze Tafel
        func band(_ i: Item) -> Bool { wide && i.role == .picture && i.size.width > area.width * 0.5 }
        p.bands = rest.filter(band)
        for key in wide ? Set(rest.filter { !band($0) }.map(\.column)).sorted() : [0] {
            var c = Column()
            for i in rest where !band(i) && (!wide || i.column == key) {
                if i.beside, let row = c.rows.last, broad(row + [i]) <= area.width * (wide ? 0.7 : 1) { c.rows[c.rows.count - 1].append(i) } else { c.rows.append([i]) }
                if i.role != .picture { c.pictures = false }
            }
            guard !c.rows.isEmpty else { continue }
            c.width = c.rows.map(broad).max() ?? 0
            c.height = c.rows.reduce(0) { $0 + ($1.map(\.size.height).max() ?? 0) } + gap * CGFloat(c.rows.count - 1)
            p.columns.append(c)
        }
        p.between = unit * 2.4
        p.head = p.titles.isEmpty ? 0 : high(p.titles) + (rest.isEmpty ? 0 : gap * 1.3)
        if !p.bands.isEmpty { p.head += high(p.bands) + (p.columns.isEmpty ? 0 : gap * 1.5) }
        // Mehrere Bilder: so viele nebeneinander, dass alle möglichst groß bleiben
        for n in p.columns.indices where p.columns[n].pictures && p.columns[n].rows.count > 1 && p.columns[n].rows.allSatisfy({ $0.count == 1 }) {
            let all = p.columns[n].rows.flatMap { $0 }, others = p.columns.indices.filter { $0 != n }.reduce(0) { $0 + p.columns[$1].width + p.between }
            var best: CGFloat = 0
            for across in 1...min(4, all.count) {
                var c = Column()
                c.rows = stride(from: 0, to: all.count, by: across).map { Array(all[$0..<min($0 + across, all.count)]) }
                c.width = c.rows.map(broad).max() ?? 0
                c.height = c.rows.reduce(0) { $0 + ($1.map(\.size.height).max() ?? 0) } + gap * CGFloat(c.rows.count - 1)
                let k = min(area.width / (c.width + others), area.height / (p.head + c.height))
                if k > best * 1.02 { best = k; p.columns[n] = c }
            }
        }
        let width = max((p.titles + p.bands).map(\.size.width).max() ?? 0, p.columns.reduce(0) { $0 + $1.width } + p.between * CGFloat(max(0, p.columns.count - 1)))
        p.k = min(1.45, area.width / max(1, width), area.height / max(1, p.head + (p.columns.map(\.height).max() ?? 0)))
        return p
    }

    private func arrange() {
        guard region.width > 60 else { return }
        for _ in 0..<12 {
            let live = items.filter { $0.dying == nil && !$0.inks.isEmpty }
            guard !live.isEmpty else { return }
            let p = plan(live), k = p.k, area = sheet
            // Voll: Das Älteste macht Platz, statt dass alles unlesbar klein wird
            if k < (p.columns.allSatisfy(\.pictures) ? 0.42 : 0.64), let full = p.columns.max(by: { $0.height < $1.height }), live.count > 1, let old = p.titles.count > 1 ? p.titles[0] : full.rows.count > 1 ? full.rows[0][0] : live.first(where: { $0.role != .title }), old !== live.last {
                old.dying = clock
                queue.removeAll { $0.item === old }
                continue
            }
            func put(_ i: Item, _ x: CGFloat, _ y: CGFloat, _ k: CGFloat) {
                let g = SIMD3(Double(x), Double(y), Double(k))
                if i.goal == nil { i.place = g; i.speed = SIMD3(repeating: 0) }
                i.goal = g
            }
            // Neben langen Rechnungen schrumpfen Bilder nicht mit, solange Platz ist
            let texts = p.columns.filter { !$0.pictures }, pictures = p.columns.filter(\.pictures), gaps = p.between * k * CGFloat(max(0, p.columns.count - 1))
            let own = texts.isEmpty || pictures.isEmpty ? k : max(k, min(1.1, (area.height - p.head * k) / max(1, pictures.map(\.height).max() ?? 0),
                                                                        (area.width - gaps - texts.reduce(0) { $0 + $1.width } * k) / max(1, pictures.reduce(0) { $0 + $1.width })))
            func scale(_ c: Column) -> CGFloat { c.pictures ? own : k }
            let room = p.columns.map { $0.height * scale($0) }.max() ?? 0, used = p.columns.reduce(0) { $0 + $1.width * scale($1) } + gaps
            var y = area.midY - (p.head * k + room) / 2
            for t in p.titles { put(t, area.midX - t.size.width * k / 2, y, k); y += (t.size.height + gap) * k }
            if !p.titles.isEmpty { y += gap * 0.3 * k }
            for b in p.bands { put(b, area.midX - b.size.width * k / 2, y, k); y += (b.size.height + gap) * k }
            y = area.midY - (p.head * k + room) / 2 + p.head * k
            // Übrige Breite geht in die Zwischenräume: Die Spalten rücken auseinander und füllen die Tafel
            let more = p.columns.count > 1 ? min((area.width - used) / CGFloat(p.columns.count + 1), unit * 5) : 0
            var x = area.midX - (used + more * CGFloat(p.columns.count - 1)) / 2
            for c in p.columns {
                let s = scale(c)
                // Text beginnt überall auf gleicher Höhe, ein Bild steht mittig daneben
                var cy = y + (c.pictures || texts.count < 2 ? (room - c.height * s) / 2 : 0)
                for row in c.rows {
                    let tall = row.map(\.size.height).max() ?? 0
                    var cx = x + (row.allSatisfy { $0.role == .picture } || c.rows.count == 1 ? (c.width - broad(row)) * s / 2 : 0)
                    for i in row { put(i, cx, cy + (tall - i.size.height) * s / 2, s); cx += (i.size.width + aside) * s }
                    cy += (tall + gap) * s
                }
                x += c.width * s + p.between * k + more
            }
            return
        }
    }

    // MARK: Je Bild

    /// Ein Bild weiter. Liefert, wie sich der Schwarm um die Tafel legen soll (nil = zu).
    func step(dt raw: Double, canvas: CGRect, unit scale: Float, tone: Persona.RGB, speaking: Bool) -> SwarmEngine.Host? {
        let dt = min(max(0, raw), 0.1)
        clock += dt
        items.removeAll { $0.dying.map { clock - $0 > 1.3 } ?? false }
        guard isOpen else { return nil }
        if CreationStage.shared.isOpen { close(); return nil }
        if speaking || !queue.isEmpty { touched = clock } else if clock - touched > Self.patience { close(); return nil }
        guard frame.width > 60, frame.height > 60, canvas.width > 60 else { return nil }

        let now = frame.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
        if abs(now.width - region.width) + abs(now.height - region.height) + abs(now.minX - region.minX) + abs(now.minY - region.minY) > 0.5 { region = now; arrange() }
        if tone != base { base = tone; for i in items { i.image = nil; i.merged = 0; i.images = i.images.map { _ in nil } } }
        if !waiting.isEmpty {
            let batch = waiting
            waiting = []
            var n = 0
            while n < batch.count {
                let l = batch[n], run = batch[n...].prefix { BoardDrawing.isShape($0.kind) }
                if !run.isEmpty { if unit == 0 { set(BoardLine(kind: .hide), plots: []) }; draw(Array(run)); n += run.count; continue }
                set(l, plots: l.kind == .graph ? Array(batch[(n + 1)...].prefix { ![.graph, .wipe].contains($0.kind) }.filter { $0.kind == .also }) : [])
                n += 1
            }
        }
        for i in items {
            guard let g = i.goal else { continue }
            let w = 6.0
            i.speed += ((g - i.place) * w * w - i.speed * 2 * w) * dt
            i.place += i.speed * dt
        }
        // Erst schreiben, wenn sich der Schwarm geöffnet hat – sonst stünde die Schrift mitten in der Kugel
        if clock - opened > 0.85 { advance(dt) }

        let mid = CGPoint(x: region.midX - canvas.width / 2, y: region.midY - canvas.height / 2)
        return .init(center: SIMD2(Float(mid.x), -Float(mid.y)) / scale, half: SIMD2(Float(region.width), Float(region.height)) / (2 * scale),
                     pen: Self.calm ? nil : pen.map { SIMD2(Float($0.x - canvas.width / 2), -Float($0.y - canvas.height / 2)) / scale })
    }

    private func advance(_ dt: Double) {
        guard !queue.isEmpty else { pen = nil; return }
        // Kommt er dem Sprechen nicht hinterher, schreibt er schneller
        let left = queue.reduce(0) { $0 + $1.item.inks[$1.ink].seconds }
        var time = dt * min(9, max(1, left / 2.4))
        while time > 1e-9, let (item, ink) = queue.first {
            if item.start[ink] == nil { begin(item, ink) }
            let need = max(0.004, item.inks[ink].seconds), part = min(time, need - progress)
            progress += part; time -= part
            let b = item.inks[ink].box, f = progress / need
            let p = item.at(CGPoint(x: b.minX + b.width * f, y: b.midY + b.height * 0.42 * sin(f * 2 * .pi)))
            let k = 1 - exp(-dt * 26)
            pen = pen.map { CGPoint(x: $0.x + (p.x - $0.x) * k, y: $0.y + (p.y - $0.y) * k) } ?? p
            if progress >= need - 1e-9 { queue.removeFirst(); progress = 0 }
        }
    }

    private func begin(_ item: Item, _ ink: Int) {
        item.start[ink] = clock
        item.from[ink] = pen ?? item.at(CGPoint(x: item.inks[ink].box.midX, y: item.inks[ink].box.midY))
        item.grains[ink] = item.inks[ink].grains()
        item.images[ink] = picture(of: item, ink)
    }
    private static let pixels: CGFloat = {
        #if os(macOS)
        2.5
        #else
        3
        #endif
    }()
    private static func margin(_ b: CGRect) -> CGRect { b.insetBy(dx: -7, dy: -7) }
    private func picture(of item: Item, _ ink: Int) -> CGImage? {
        BoardPen.image([item.inks[ink]], grains: [item.grains[ink]], area: Self.margin(item.inks[ink].box), pixels: Self.pixels, base: base)
    }

    /// Fertig Geschriebenes zu einem Bild zusammenlegen (nebenher), damit jedes Bild billig bleibt.
    private func merge(_ i: Item) {
        guard !i.merging, i.dying == nil, i.merged < i.inks.count || i.tone != base, let s = i.start.last, let s, clock - s > 1.4, !i.start.contains(where: { $0 == nil }) else { return }
        i.merging = true
        let inks = i.inks, grains = i.grains, area = i.area, tone = base
        Task {
            let made = await Task.detached(priority: .userInitiated) { BoardPen.image(inks, grains: grains, area: area, pixels: Self.pixels, base: tone) }.value
            i.merging = false
            guard let made, tone == self.base else { return }
            i.image = made; i.imageArea = area; i.merged = inks.count; i.tone = tone
            for k in inks.indices { i.images[k] = nil }
        }
    }

    // MARK: Zeichnen

    /// „Bewegung reduzieren“: Schrift erscheint, ohne dass Punkte fliegen.
    private static var calm: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
    private static func ease(_ x: Double) -> Double { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }
    /// Fest gemischte Zahl 0…1.
    private static func mix(_ a: Int, _ b: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: a &* 73_856_093 ^ b &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((x ^ (x >> 31)) >> 40) / Double(1 << 24)
    }
    /// Stelle auf dem Ring in der Richtung eines Punkts.
    private func rim(_ p: CGPoint, _ turn: Double) -> CGPoint {
        let a = atan2((p.y - region.midY) / max(1, region.height), (p.x - region.midX) / max(1, region.width)) + turn
        return CGPoint(x: region.midX + cos(a) * region.width * 0.52, y: region.midY + sin(a) * region.height * 0.52)
    }

    var isEmpty: Bool { items.isEmpty }

    /// Über dem Schwarm, im selben leuchtenden Mischmodus.
    func draw(_ ctx: inout GraphicsContext, sprite: GraphicsContext.ResolvedSymbol, level: Float) {
        guard !items.isEmpty else { return }
        let calm = Self.calm
        var dots: [BoardColor?: Path] = [:], glows = 0
        func dot(_ p: CGPoint, _ r: CGFloat, _ c: BoardColor?, glow: Double, _ ctx: inout GraphicsContext) {
            dots[c, default: Path()].addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            guard glow > 0.03, glows < 420 else { return }
            glows += 1
            ctx.opacity = glow
            ctx.draw(sprite, in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        }
        let newest = queue.first?.item.id ?? items.last { $0.dying == nil }?.id
        for i in items {
            // Bilder decken (Farben bleiben rein), Punkte leuchten
            ctx.blendMode = .normal
            let gone = i.dying.map { Self.ease((clock - $0) / 0.55) } ?? 0
            // Woran er gerade ist, leuchtet; Älteres tritt etwas zurück
            let bright = (i.id == newest || i.role == .title ? 1 : 0.88) * (1 - gone) * (1 + 0.16 * Double(level))
            if let m = i.image {
                ctx.opacity = min(1, bright)
                ctx.draw(Image(decorative: m, scale: 1), in: i.rect(i.imageArea))
            }
            for k in i.merged..<max(i.merged, i.inks.count) {
                guard let s = i.start[k] else { continue }
                if i.images[k] == nil { i.images[k] = picture(of: i, k) }
                let ink = i.inks[k], life = clock - s
                if let m = i.images[k] {
                    ctx.opacity = min(1, bright) * Self.ease((life - (calm ? 0 : 0.28)) / (ink.seconds + 0.3))
                    ctx.draw(Image(decorative: m, scale: 1), in: i.rect(Self.margin(ink.box)))
                }
                guard !calm, i.dying == nil, life < ink.seconds + 1.1 else { continue }
                let b = ink.box, from = i.from[k]
                for (n, g) in i.grains[k].enumerated() where n < 60 {
                    let h = Self.mix(n, k), h2 = Self.mix(n, k + 977), order = b.width > 1 ? (Double(g.x) - b.minX) / b.width : h
                    let t = life - (order * 0.8 + h * 0.2) * ink.seconds, flight = 0.34 + 0.28 * h2
                    guard t > 0, t < flight + 0.35 else { continue }
                    let to = i.at(g), e = 1 - pow(1 - min(1, t / flight), 3)
                    // Die meisten lässt der Trupp fallen, einige kommen vom Ring herüber
                    let a = n % 5 == 0 ? rim(to, (h - 0.5) * 0.5) : CGPoint(x: from.x + (h - 0.5) * 46, y: from.y + (h2 - 0.5) * 46)
                    let d = CGVector(dx: to.x - a.x, dy: to.y - a.y), bow = (h2 - 0.5) * 0.5 * sin(e * .pi)
                    let fade = t < flight ? 1 : 1 - (t - flight) / 0.35
                    dot(CGPoint(x: a.x + d.dx * e - d.dy * bow, y: a.y + d.dy * e + d.dx * bow), 0.95 * fade + 0.2, ink.color, glow: n % 2 == 0 ? 0.55 * fade * min(1, t * 8) : 0, &ctx)
                }
            }
            ctx.blendMode = .plusLighter
            // Weggewischt: Ein Teil der Punkte kehrt in den Schwarm zurück
            if let d = i.dying, !calm {
                let every = max(1, i.grains.reduce(0) { $0 + $1.count } / 150)
                var n = 0
                for (k, gs) in i.grains.enumerated() { for g in gs {
                    n += 1
                    guard n % every == 0 else { continue }
                    let h = Self.mix(n, k), t = (clock - d - h * 0.35) / 0.85
                    guard t > 0, t < 1 else { continue }
                    let a = i.at(g), to = rim(a, (h - 0.5) * 0.9), e = t * t * (1.5 - 0.5 * t), v = CGVector(dx: to.x - a.x, dy: to.y - a.y), bow = (h - 0.5) * 0.7 * sin(e * .pi)
                    dot(CGPoint(x: a.x + v.dx * e - v.dy * bow, y: a.y + v.dy * e + v.dx * bow), 1.1, i.inks[k].color, glow: 0.5 * (1 - t * t), &ctx)
                } }
            }
            merge(i)
        }
        ctx.blendMode = .plusLighter
        if !calm { glint(level, &ctx, dot) }
        for (c, p) in dots {
            let rgb = (c?.rgb ?? base).mix(.white, 0.5)
            ctx.opacity = 0.95
            ctx.fill(p, with: .color(Color(red: rgb.r, green: rgb.g, blue: rgb.b)))
        }
    }

    /// Fertige Schrift lebt weiter: Hier und da funkelt ein Punkt auf, beim Sprechen mehr.
    private func glint(_ level: Float, _ ctx: inout GraphicsContext, _ dot: (CGPoint, CGFloat, BoardColor?, Double, inout GraphicsContext) -> Void) {
        glints.removeAll { clock - $0.born > $0.life || $0.item.dying != nil }
        if glints.count < 10 + Int(level * 26), let i = items.filter({ $0.dying == nil && $0.merged > 0 }).randomElement(), let k = (0..<i.merged).randomElement(), !i.grains[k].isEmpty {
            glints.append((i, k, Int.random(in: 0..<i.grains[k].count), clock, .random(in: 0.6...1.5)))
        }
        for g in glints {
            let t = (clock - g.born) / g.life, s = sin(t * .pi)
            dot(g.item.at(g.item.grains[g.ink][g.grain]), 0.7 + 0.7 * s, g.item.inks[g.ink].color, 0.75 * s, &ctx)
        }
    }

    // MARK: Fürs Modell und für Vorlesehilfen

    var readable: [String] { lines.compactMap { l in BoardScript.readable(l).map { (l.id.map { "#\($0) " } ?? "") + $0 } } }

    /// Alles sofort fertig zeigen (Prüfungen).
    func finishWriting() { while let (i, k) = queue.first { if i.start[k] == nil { begin(i, k) }; i.start[k] = clock - 5; queue.removeFirst() }; progress = 0; pen = nil }
}

extension Prefs {
    /// OSKAR schreibt und zeichnet beim Erklären in den Schwarm.
    static var swarmBoard: Bool { UserDefaults.standard.object(forKey: "swarmBoard") as? Bool ?? true }
}

/// Platzhalter in der Hauptansicht: hält die Fläche frei, meldet ihre Lage und trägt den Schließen-Knopf.
struct SwarmBoardSlot: View {
    @State private var board = SwarmBoard.shared

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { board.frame = $0 }
            .accessibilityElement()
            .accessibilityLabel("Tafel")
            .accessibilityValue(board.readable.joined(separator: ". "))
            .overlay(alignment: .topTrailing) {
                Button { board.close() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.4)).accessibilityLabel("Tafel schließen")
            }
    }
}
