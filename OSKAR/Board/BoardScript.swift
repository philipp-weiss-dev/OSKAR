import Foundation

/// Kreidefarben der Tafel. Ohne Angabe schreibt der Schwarm in seiner eigenen Farbe.
enum BoardColor: String, CaseIterable, Sendable {
    case weiss, gelb, orange, rot, rosa, violett, blau, tuerkis, gruen

    private static let names: [String: BoardColor] = {
        var d = Dictionary(uniqueKeysWithValues: BoardColor.allCases.map { ($0.rawValue, $0) })
        d.merge(["weiß": .weiss, "white": .weiss, "yellow": .gelb, "red": .rot, "pink": .rosa, "lila": .violett, "purple": .violett, "violet": .violett,
                 "blue": .blau, "türkis": .tuerkis, "cyan": .tuerkis, "grün": .gruen, "green": .gruen]) { a, _ in a }
        return d
    }()
    static func from(_ s: String) -> BoardColor? { names[s.lowercased()] }

    /// Helle, auf Schwarz gut lesbare Töne.
    var rgb: Persona.RGB {
        switch self {
        case .weiss: .init(r: 0.95, g: 0.97, b: 1)
        case .gelb: .init(r: 1, g: 0.86, b: 0.38)
        case .orange: .init(r: 1, g: 0.66, b: 0.32)
        case .rot: .init(r: 1, g: 0.47, b: 0.45)
        case .rosa: .init(r: 1, g: 0.58, b: 0.80)
        case .violett: .init(r: 0.76, g: 0.62, b: 1)
        case .blau: .init(r: 0.45, g: 0.70, b: 1)
        case .tuerkis: .init(r: 0.36, g: 0.92, b: 0.92)
        case .gruen: .init(r: 0.48, g: 0.94, b: 0.58)
        }
    }
}

/// Eine Anweisung an die Tafel, z. B. „formel gelb #a: x^2“.
struct BoardLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case wipe, hide, title, text, formula
        case graph, also, point, tangent, area
        case picture, line, arrow, circle, polygon, arc, angle, word
        case bars, flow, lattice
        case mark, erase
    }
    /// Gewünschter Platz: eine Spalte oder rechts neben dem Vorigen. Ohne Angabe verteilt die Tafel selbst.
    enum Place: Equatable, Sendable { case left, middle, right, beside }
    private static let places: [String: Place] = ["links": .left, "left": .left, "mitte": .middle, "mittig": .middle, "middle": .middle, "center": .middle, "rechts": .right, "right": .right,
                                                  "neben": .beside, "daneben": .beside, "beside": .beside]
    static func place(_ s: String) -> Place? { places[s.lowercased()] }

    var kind: Kind
    var body = ""
    var place: Place?
    var color: BoardColor?
    /// Name, unter dem sich die Zeile später markieren oder wegwischen lässt.
    var id: String?
    var dashed = false
    var filled = false
    /// Doppellinie, etwa für eine Doppelbindung.
    var double = false
}

/// Die Sprache, in der das Modell an die Tafel schreibt: Blöcke <tafel>…</tafel> mitten in der Antwort, eine Anweisung je Zeile.
/// Vorgelesen wird davon nichts; geschrieben wird genau dann, wenn die Stimme die Stelle erreicht.
enum BoardScript {
    private static let kinds: [String: BoardLine.Kind] = [
        "neu": .wipe, "leer": .wipe, "wischen": .wipe, "new": .wipe, "clear": .wipe, "weg": .hide, "schließen": .hide, "zu": .hide, "close": .hide, "hide": .hide,
        "titel": .title, "überschrift": .title, "title": .title, "heading": .title, "text": .text, "satz": .text, "notiz": .text, "note": .text,
        "formel": .formula, "gleichung": .formula, "rechnung": .formula, "formula": .formula, "equation": .formula, "math": .formula, "mathe": .formula,
        "graph": .graph, "funktion": .graph, "plot": .graph, "function": .graph, "dazu": .also, "auch": .also, "also": .also,
        "punkt": .point, "point": .point, "tangente": .tangent, "tangent": .tangent, "fläche": .area, "flaeche": .area, "area": .area,
        "bild": .picture, "zeichnung": .picture, "skizze": .picture, "picture": .picture, "drawing": .picture,
        "linie": .line, "strecke": .line, "line": .line, "pfeil": .arrow, "vektor": .arrow, "arrow": .arrow, "kreis": .circle, "circle": .circle,
        "vieleck": .polygon, "dreieck": .polygon, "rechteck": .polygon, "polygon": .polygon, "triangle": .polygon, "bogen": .arc, "arc": .arc,
        "winkel": .angle, "angle": .angle, "wort": .word, "beschriftung": .word, "label": .word, "word": .word,
        "ellipse": .circle, "oval": .circle, "kugel": .circle, "atom": .circle, "ion": .circle, "quadrat": .polygon, "square": .polygon, "rectangle": .polygon, "strich": .line, "bindung": .line, "bond": .line,
        "gitter": .lattice, "kristall": .lattice, "kristallgitter": .lattice, "ionengitter": .lattice, "lattice": .lattice,
        "balken": .bars, "bars": .bars, "ablauf": .flow, "kette": .flow, "flow": .flow,
        "markiere": .mark, "markieren": .mark, "mark": .mark, "highlight": .mark, "lösche": .erase, "entferne": .erase, "erase": .erase,
    ]

    static func parse(_ block: String) -> [BoardLine] {
        // Mehrzeilige Umgebungen („\begin{aligned} … \end{aligned}“) gehören in eine Zeile
        var rows: [String] = [], open = 0
        for r in block.components(separatedBy: .newlines) {
            if open > 0, !rows.isEmpty { rows[rows.count - 1] += " " + r } else { rows.append(r) }
            open += r.components(separatedBy: "\\begin{").count - r.components(separatedBy: "\\end{").count
        }
        return rows.prefix(60).compactMap(line)
    }

    private static let header = try! NSRegularExpression(pattern: #"^\s*(?:[-*•]\s+)?([\p{L}]+)((?:\s+#?[\p{L}\p{N}_-]+){0,5})\s*(?::\s*(.*))?$"#)

    /// Farbe trotz Tippfehler oder Zusatz („gruenn“, „hellblau“).
    static func color(_ w: String) -> BoardColor? {
        if let c = BoardColor.from(w) { return c }
        let t = w.lowercased(), names = ["weiss", "weiß", "gelb", "orange", "rot", "rosa", "violett", "lila", "blau", "tuerkis", "türkis", "gruen", "grün", "white", "yellow", "red", "purple", "blue", "green"]
        for p in ["hell", "dunkel", "light", "dark"] where t.hasPrefix(p) { if let c = BoardColor.from(String(t.dropFirst(p.count))) { return c } }
        return closest(t, names).flatMap(BoardColor.from)
    }
    /// Das gemeinte Wort bei einem kleinen Vertipper: ein Zeichen daneben, bei langen Wörtern zwei.
    private static func closest(_ w: String, _ words: some Sequence<String>) -> String? {
        guard w.count >= 4 else { return nil }
        let a = Array(w)
        func distance(_ b: [Character]) -> Int {
            var before = Array(0...b.count), older = before
            for i in 1...a.count {
                var now = [i] + [Int](repeating: 0, count: b.count)
                for j in 1...b.count {
                    now[j] = min(before[j] + 1, now[j - 1] + 1, before[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                    if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { now[j] = min(now[j], older[j - 2] + 1) }
                }
                older = before; before = now
            }
            return before[b.count]
        }
        let hit = words.filter { $0.count >= 4 && abs($0.count - a.count) < 3 }.map { ($0, distance(Array($0))) }.min { ($0.1, $0.0) < ($1.1, $1.0) }
        return hit.flatMap { $0.1 <= (min(a.count, $0.0.count) >= 7 ? 2 : 1) ? $0.0 : nil }
    }
    /// Braucht dieser Befehl Zahlen (oder #Namen), um überhaupt etwas zu zeichnen?
    private static func measured(_ k: BoardLine.Kind) -> Bool { BoardDrawing.isShape(k) || [.point, .tangent, .area, .lattice].contains(k) }

    /// Zeichenbefehle werden auch mit Vertippern verstanden. Geht es gar nicht, bleibt die Zeile weg: Rohe Anweisungen stehen nie an der Tafel.
    private static func drawing(_ t: String, _ m: NSTextCheckingResult) -> (line: BoardLine?, raw: Bool)? {
        let ns = t as NSString
        guard m.range(at: 3).location != NSNotFound else { return nil }
        let body = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
        guard body.range(of: #"^(x\s*=\s*)?[(#\-−.\d]|^(π|pi\b)"#, options: .regularExpression) != nil else { return nil }
        let word = ns.substring(with: m.range(at: 1)).lowercased(), many = body.range(of: #"^[(]?-?[\d.]+[)]?(\s*[ ,x×]\s*[(]?-?[\d.]+)+|^#"#, options: .regularExpression) != nil
        var l = BoardLine(kind: .text, body: body), told = false
        for w in ns.substring(with: m.range(at: 2)).split(separator: " ").map(String.init) {
            let v = w.lowercased()
            if w.hasPrefix("#") { l.id = String(v.dropFirst()); told = true }
            else if let c = color(w) { l.color = c; told = true }
            else if let p = BoardLine.place(w) { l.place = p }
            else if v.hasPrefix("gestrich") || v == "dashed" { l.dashed = true; told = true }
            else if v.hasPrefix("gef") || v == "filled" { l.filled = true; told = true }
            else if v.hasPrefix("doppel") || v == "double" { l.double = true; told = true }
        }
        let kind = kinds[word] ?? (many ? closest(word, kinds.keys).flatMap { kinds[$0] } : nil)
        if let kind, measured(kind) { l.kind = kind; return (l, false) }
        return kind == nil && many && told ? (nil, true) : nil
    }

    private static func line(_ raw: String) -> BoardLine? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("```") else { return nil }
        let ns = t as NSString
        let head = header.firstMatch(in: t, range: NSRange(location: 0, length: ns.length))
        if let head, let d = drawing(t, head) { return d.line }
        // Ohne Zahlen ist „Punkt: …“ oder „Ion: …“ gewöhnlicher Text
        if let m = head, let kind = kinds[ns.substring(with: m.range(at: 1)).lowercased()], !measured(kind) {
            let bare = m.range(at: 3).location == NSNotFound
            var l = BoardLine(kind: kind, body: bare ? "" : ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces))
            var known = true
            for w in ns.substring(with: m.range(at: 2)).split(separator: " ").map(String.init) {
                if w.hasPrefix("#") { l.id = String(w.dropFirst()).lowercased() }
                else if let c = color(w) { l.color = c }
                else if let p = BoardLine.place(w) { l.place = p }
                else if ["gestrichelt", "dashed"].contains(w.lowercased()) { l.dashed = true }
                else if ["gefüllt", "filled"].contains(w.lowercased()) { l.filled = true }
                else if kind == .picture, w.allSatisfy(\.isNumber) { continue }
                else { known = false }
            }
            // „Weg damit“ ohne Doppelpunkt ist ein Satz, keine Anweisung
            if known, !bare || [.wipe, .hide, .picture, .mark, .erase].contains(kind) {
                if (kind == .mark || kind == .erase), l.id == nil { l.id = l.body.replacingOccurrences(of: "#", with: "").lowercased().trimmingCharacters(in: .whitespaces) }
                let empty = l.body.isEmpty && ![.wipe, .hide, .picture, .mark, .erase].contains(kind)
                return empty ? nil : l
            }
        }
        let math = t.contains("\\") || (t.contains("=") && t.range(of: #"\p{L}{4,}"#, options: .regularExpression) == nil)
        return BoardLine(kind: math ? .formula : .text, body: t)
    }

    // MARK: Blöcke im Antworttext

    static let open = "<tafel>", close = "</tafel>"
    private static let block = try! NSRegularExpression(pattern: #"[ \t]*<tafel>([\s\S]*?)(?:</tafel>|\z)"#, options: [.caseInsensitive])

    static func contains(_ text: String) -> Bool { text.range(of: open, options: .caseInsensitive) != nil }

    private static func replace(_ text: String, with make: (String) -> String) -> String {
        guard contains(text) else { return text }
        let ns = text as NSString
        var out = "", at = 0
        for m in block.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + make(ns.substring(with: m.range(at: 1)))
            at = m.range.location + m.range.length
        }
        out += ns.substring(from: at)
        return out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    /// Text ohne Tafel-Blöcke.
    static func strip(_ text: String) -> String { replace(text) { _ in "" } }

    /// Für den Chat: Was an der Tafel stand, als lesbare Zeilen.
    static func readable(_ text: String) -> String {
        replace(text) { b in
            let rows = parse(b).compactMap(readable)
            return rows.isEmpty ? "" : "\n\n" + rows.joined(separator: "\n") + "\n\n"
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func readable(_ l: BoardLine) -> String? {
        switch l.kind {
        case .title: return BoardMath.spoken(l.body)
        case .text: return BoardMath.spoken(l.body)
        case .formula: return BoardMath.sentence(l.body) ? BoardMath.spoken(l.body) : MathNode.parse(BoardMath.uncolored(l.body)).plain
        case .graph, .also: return "Graph: " + BoardMath.spoken(l.body.split(separator: ";").first.map(String.init) ?? l.body)
        case .bars, .flow: return BoardMath.spoken(l.body)
        case .lattice: return "Gitter: " + BoardMath.spoken(l.body)
        default: return nil
        }
    }

    /// Antwort in Abschnitte teilen: gesprochener Text und das, was danach an die Tafel kommt.
    static func steps(_ text: String) -> [(text: String, lines: [BoardLine])] {
        let ns = text as NSString
        var out: [(String, [BoardLine])] = [], at = 0
        for m in block.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append((ns.substring(with: NSRange(location: at, length: m.range.location - at)), parse(ns.substring(with: m.range(at: 1)))))
            at = m.range.location + m.range.length
        }
        return out
    }

    /// Ersetzt Blöcke in einem Text, während er noch entsteht, durch kurze Marken wie „[tafel-b]“. Die laufen als gewöhnliche
    /// Regie-Anweisung durch die Sprachausgabe (nie vorgelesen) und sagen dort, wann was geschrieben wird.
    struct Filter {
        private var held = ""
        private var inside = false
        private(set) var blocks: [[BoardLine]] = []

        mutating func feed(_ delta: String, last: Bool = false) -> String {
            held += delta
            var out = ""
            while true {
                if inside {
                    if let r = held.range(of: BoardScript.close, options: .caseInsensitive) {
                        out += mark(String(held[..<r.lowerBound]))
                        held = String(held[r.upperBound...]); inside = false
                        continue
                    }
                    if last { out += mark(held); held = ""; inside = false }
                    return out
                }
                if let r = held.range(of: BoardScript.open, options: .caseInsensitive) {
                    out += held[..<r.lowerBound]
                    held = String(held[r.upperBound...]); inside = true
                    continue
                }
                // Ein angefangenes „<taf“ zurückhalten, bis klar ist, was es wird
                let tail = last ? nil : held.lastIndex(of: "<").flatMap { BoardScript.open.hasPrefix(held[$0...].lowercased()) ? $0 : nil }
                out += held[..<(tail ?? held.endIndex)]
                held = tail.map { String(held[$0...]) } ?? ""
                return out
            }
        }

        private mutating func mark(_ body: String) -> String {
            let lines = BoardScript.parse(body)
            guard !lines.isEmpty else { return " " }
            blocks.append(lines)
            return " [\(BoardScript.tag(blocks.count - 1))] "
        }
    }

    /// Führt eine Textbearbeitung aus, ohne dass sie in die Blöcke eingreift.
    static func keepingBlocks(_ text: String, _ edit: (String) -> String) -> String {
        guard contains(text) else { return edit(text) }
        var kept: [String] = []
        var out = edit(replace(text) { b in kept.append(b); return " [\(tag(kept.count - 1))] " })
        for (i, b) in kept.enumerated() { out = out.replacingOccurrences(of: "[\(tag(i))]", with: "\n<tafel>\(b)</tafel>") }
        return out
    }

    /// Marke aus Buchstaben (Ziffern erkennt `EmotionText` nicht als Regie-Anweisung).
    static func tag(_ n: Int) -> String {
        var n = n, s = ""
        repeat { s = String(UnicodeScalar(UInt8(97 + n % 26))) + s; n = n / 26 - 1 } while n >= 0
        return "tafel-" + s
    }
    static func index(ofTag t: String) -> Int? {
        let t = t.lowercased().trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("tafel-") else { return nil }
        let s = t.dropFirst(6)
        guard !s.isEmpty, s.count < 5, s.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return s.utf8.reduce(0) { $0 * 26 + Int($1) - 96 } - 1
    }
}
