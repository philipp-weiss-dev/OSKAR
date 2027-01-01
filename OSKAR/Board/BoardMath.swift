import CoreGraphics
import Foundation

/// Setzt Formeln (`MathNode`) und Fließtext mit eingestreuten Formeln als Züge des Schwarms.
@MainActor
enum BoardMath {
    /// Farbe einer Klammer als unsichtbares Zeichen: So trägt der gemeinsame Formel-Leser Farben mit, ohne sie zu kennen.
    nonisolated private static let tintBase: UInt32 = 0xE100
    nonisolated private static let tintEnd = "\u{E0FF}"

    static func formula(_ latex: String, size: CGFloat) -> BoardBox {
        box(MathNode.parse(colored(clean(latex))), size, 0)
    }

    nonisolated private static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        for (a, b) in [("\\[", "\\]"), ("\\(", "\\)"), ("$$", "$$"), ("$", "$")] where t.hasPrefix(a) && t.hasSuffix(b) && t.count > a.count + b.count {
            t = String(t.dropFirst(a.count).dropLast(b.count))
        }
        return t
    }

    nonisolated private static let tint = try! NSRegularExpression(pattern: #"\\(?:textcolor|color)\s*\{([^{}]*)\}\s*\{"#)
    /// „\textcolor{gelb}{x}“ → Klammer mit Farbzeichen.
    nonisolated static func colored(_ s: String) -> String { recolor(s) { c, inner in
        guard let c, let n = BoardColor.allCases.firstIndex(of: c), let u = UnicodeScalar(tintBase + UInt32(n)) else { return "{\(inner)}" }
        return "\\left\(Character(u)) \(inner) \\right\(tintEnd)"
    } }
    nonisolated static func uncolored(_ s: String) -> String { recolor(clean(s)) { _, inner in "{\(inner)}" } }

    nonisolated private static func recolor(_ s: String, _ make: (BoardColor?, String) -> String) -> String {
        var s = s
        for _ in 0..<20 {
            let ns = s as NSString
            // Die letzte zuerst: Darin steckt keine weitere
            guard let m = tint.matches(in: s, range: NSRange(location: 0, length: ns.length)).last else { break }
            let start = m.range.location + m.range.length
            var depth = 1, end = start
            while end < ns.length {
                let ch = ns.character(at: end)
                if ch == 92 { end += 2; continue }
                if ch == 123 { depth += 1 } else if ch == 125 { depth -= 1; if depth == 0 { break } }
                end += 1
            }
            end = min(end, ns.length)
            let inner = ns.substring(with: NSRange(location: start, length: end - start))
            let rest = end < ns.length ? ns.substring(from: end + 1) : ""
            s = ns.substring(to: m.range.location) + make(BoardColor.from(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)), inner) + rest
        }
        return s
    }

    /// Text mit $Formeln$ als reiner Text.
    nonisolated static func spoken(_ s: String) -> String {
        pieces(s).map { $0.math ? MathNode.parse(uncolored($0.text)).plain : $0.text }.joined().replacingOccurrences(of: "**", with: "")
    }

    nonisolated private static func pieces(_ s: String) -> [(text: String, math: Bool)] {
        let parts = s.components(separatedBy: "$")
        // Ungerade Zahl von Zeichen: Dollar sind wörtlich gemeint
        guard parts.count > 2, parts.count % 2 == 1 else { return [(s, false)] }
        return parts.enumerated().map { ($1, $0 % 2 == 1) }.filter { !$0.0.isEmpty }
    }

    // MARK: Fließtext

    static func paragraph(_ s: String, face: BoardPen.Face = .text, size: CGFloat, width: CGFloat, centered: Bool = false) -> BoardBox {
        var words: [(BoardBox, gap: Bool)] = []
        var glued = false   // direkt anschließend, z. B. das Komma hinter einer Formel
        for p in pieces(s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")) {
            if p.math { words.append((formula(p.text, size: size), !glued)); glued = true; continue }
            if p.text.first?.isWhitespace == true { glued = false }
            for w in p.text.split(whereSeparator: \.isWhitespace) {
                words.append((BoardPen.write(String(w), face, size), !glued)); glued = false
            }
            glued = p.text.last?.isWhitespace == false
        }
        let space = size * 0.27
        var rows: [BoardBox] = [], row = BoardBox()
        for (w, gap) in words {
            var w = w
            if w.width > width { w = w.scaled(width / w.width) }
            let g = gap && row.width > 0 ? space : 0
            if row.width > 0, gap, row.width + g + w.width > width { rows.append(row); row = BoardBox() }
            row.append(w, gap: row.width > 0 ? g : 0)
        }
        if row.width > 0 { rows.append(row) }
        return stack(rows, gap: size * 0.36, centered: centered)
    }

    static func stack(_ rows: [BoardBox], gap: CGFloat, centered: Bool = false) -> BoardBox {
        var out = BoardBox(), y: CGFloat = 0
        let wide = rows.map(\.width).max() ?? 0
        for (i, r) in rows.enumerated() {
            if i > 0 { y += rows[i - 1].down + gap + r.up }
            out.place(r, x: centered ? (wide - r.width) / 2 : 0, y: y)
        }
        out.width = wide
        return out
    }

    // MARK: Formel

    private static let relations = Set("=≠≤≥<>≈≡⇒⟹⇔⟺→⟶←↔⇐∈∉⊂⊆⊃⊇∼≃≅∝≔↦⊨⊢⟂∥⟸")
    private static let binaries = Set("+−±∓×÷⋅∗∘∪∩∧∨∖⊕⊗⋆•")
    private static let big = Set("∑∏⋃⋂⨁∐∫∬∭∮")
    private static let openers = Set("([{⟨⌊⌈")

    private static func glyph(_ s: String, _ size: CGFloat, _ face: BoardPen.Face = .math) -> BoardBox { BoardPen.write(s, face, size, pace: 0.07) }
    /// Höhe der Bruchstriche und Rechenzeichen über der Grundlinie.
    private static func axis(_ size: CGFloat) -> CGFloat { size * 0.27 }
    private static func pen(_ size: CGFloat) -> CGFloat { max(1.3, size * 0.075) }

    private static func box(_ n: MathNode, _ size: CGFloat, _ depth: Int) -> BoardBox {
        guard depth < 24 else { return BoardBox() }
        let small = max(9, size * 0.7)
        switch n {
        case .row(let a): return row(a, size, depth)
        case .ident(let s): return glyph(s, size, s.unicodeScalars.allSatisfy { $0.isASCII || (0x370...0x3FF).contains($0.value) } ? .slanted : .math)
        case .number(let s): return glyph(s, size)
        case .op(let s):
            guard s.count == 1, let c = s.first, big.contains(c) else { return glyph(s, size) }
            // Große Zeichen mittig auf der Rechenachse
            var b = glyph(s, size * ("∫∬∭∮".contains(c) ? 1.75 : 1.55))
            let r = b.inks.reduce(CGRect.null) { $0.union($1.box) }
            guard !r.isNull else { return b }
            let lift = -axis(size) - r.midY
            b.inks = b.inks.map { $0.moved(-r.minX + size * 0.04, lift) }
            b.up = -(r.minY + lift); b.down = r.maxY + lift; b.width = r.width + size * 0.1
            return b
        case .text(let s): return paragraph(s, size: size * 0.92, width: 4000)
        case .name(let s): return glyph(s, size)
        case .space: return BoardBox(width: size * 0.5)
        case .frac(let a, let b, let line):
            let part = depth == 0 ? size * 0.9 : max(9, size * 0.76)
            let top = box(a, part, depth + 1), low = box(b, part, depth + 1), w = max(top.width, low.width) + size * 0.24, y = -axis(size), air = size * 0.17
            var out = BoardBox()
            out.place(top, x: (w - top.width) / 2, y: y - air - top.down)
            if line { out.inks += BoardPen.stroke([CGPoint(x: size * 0.04, y: y), CGPoint(x: w - size * 0.04, y: y)], width: pen(size)) }
            out.place(low, x: (w - low.width) / 2, y: y + air + low.up)
            out.width = w
            return out
        case .root(let a, let index):
            let inner = box(a, size, depth + 1), hook = size * 0.52, roof = -(inner.up + size * 0.2), floor = inner.down * 0.75
            var out = BoardBox(), x: CGFloat = 0
            if let index {
                let i = box(index, small * 0.8, depth + 1)
                out.place(i, x: 0, y: roof * 0.5); x = max(0, i.width - size * 0.2)
            }
            out.inks += BoardPen.stroke([CGPoint(x: x, y: -size * 0.2), CGPoint(x: x + hook * 0.28, y: -size * 0.28), CGPoint(x: x + hook * 0.55, y: floor), CGPoint(x: x + hook, y: roof),
                                         CGPoint(x: x + hook + inner.width + size * 0.14, y: roof)], width: pen(size))
            out.place(inner, x: x + hook + size * 0.06)
            out.up = max(out.up, -roof + pen(size)); out.width = x + hook + inner.width + size * 0.2
            return out
        case .script(let base, let sub, let sup, let limits):
            let b = box(base, size, depth), high = sup.map { box($0, small, depth + 1) }, low = sub.map { box($0, small, depth + 1) }
            if limits {
                let w = max(b.width, high?.width ?? 0, low?.width ?? 0)
                var out = BoardBox()
                out.place(b, x: (w - b.width) / 2)
                if let low { out.place(low, x: (w - low.width) / 2, y: b.down + size * 0.12 + low.up) }
                if let high { out.place(high, x: (w - high.width) / 2, y: -b.up - size * 0.14 - high.down) }
                out.width = w
                return out
            }
            var out = b
            let tall = b.up > size * 1.1
            // Ein Ableitungsstrich sitzt von sich aus oben, er wird nicht noch einmal verkleinert und angehoben
            if case .op(let s)? = sup, sub == nil, !s.isEmpty, s.allSatisfy({ $0 == "′" }) {
                out.place(glyph(s, size), x: b.width + size * 0.05)
                return out
            }
            if let low { out.place(low, x: b.width + size * 0.03, y: tall ? b.down - low.down * 0.3 : size * 0.2 + low.up * 0.15) }
            if let high { out.place(high, x: b.width + size * 0.05, y: tall ? -b.up + high.up * 0.75 : -size * 0.4 - high.down * 0.6) }
            return out
        case .accent(let a, let m, let below):
            var out = box(a, size, depth + 1)
            let w = out.width, t = pen(size) * 0.85, y = below ? out.down + size * 0.06 : -out.up - size * 0.12, h = size * 0.12
            func add(_ p: [CGPoint]) { out.inks += BoardPen.stroke(p, width: t) }
            switch m {
            case "‾", "_": add([CGPoint(x: w * 0.06, y: y), CGPoint(x: w * 0.94, y: y)])
            case "→": out.inks += BoardPen.arrow(from: CGPoint(x: w * 0.02, y: y - h * 0.3), to: CGPoint(x: w * 1.02, y: y - h * 0.3), width: t, head: size * 0.2)
            case "^": add([CGPoint(x: w / 2 - size * 0.2, y: y + h * 0.4), CGPoint(x: w / 2, y: y - h), CGPoint(x: w / 2 + size * 0.2, y: y + h * 0.4)])
            case "~": add((0...12).map { CGPoint(x: w / 2 + size * (CGFloat($0) / 12 - 0.5) * 0.44, y: y - sin(CGFloat($0) / 12 * 2 * .pi) * h * 0.6) })
            case "⏟", "⏞":
                let s: CGFloat = below ? 1 : -1, r = size * 0.14
                add([CGPoint(x: 0, y: y), CGPoint(x: r * 0.3, y: y + s * r * 0.8), CGPoint(x: r, y: y + s * r), CGPoint(x: w / 2 - r, y: y + s * r), CGPoint(x: w / 2, y: y + s * r * 2),
                     CGPoint(x: w / 2 + r, y: y + s * r), CGPoint(x: w - r, y: y + s * r), CGPoint(x: w - r * 0.3, y: y + s * r * 0.8), CGPoint(x: w, y: y)])
            default:
                let two = m == "¨"
                for x in two ? [w / 2 - size * 0.12, w / 2 + size * 0.12] : [w / 2] { out.inks.append(BoardPen.fill(BoardPen.ellipse(CGPoint(x: x, y: y - h * 0.2), t, t, steps: 12), color: nil, light: 1, seconds: 0.05)) }
            }
            if below { out.down = y + size * 0.3 } else { out.up = -y + size * 0.16 }
            return out
        case .fence(let l, let a, let r):
            if let u = l.unicodeScalars.first?.value, u >= tintBase, u < tintBase + 0x40 { return box(a, size, depth).tinted(BoardColor.allCases[min(Int(u - tintBase), BoardColor.allCases.count - 1)]) }
            let inner = box(a, size, depth)
            if l == "▢" {
                let pad = size * 0.3
                var out = BoardBox()
                out.place(inner, x: pad)
                out.up += pad; out.down += pad; out.width = inner.width + 2 * pad
                out.inks += BoardPen.stroke(BoardPen.frame(CGRect(x: 0, y: -out.up, width: out.width, height: out.height), corner: size * 0.25), width: pen(size), color: .gelb)
                return out
            }
            var out = BoardBox()
            for (k, s) in [(0, l), (1, r)] {
                if k == 1 { out.append(inner, gap: size * 0.04) }
                if !s.isEmpty { out.append(fence(s, up: inner.up, down: inner.down, size, left: k == 0), gap: k == 1 ? size * 0.04 : 0) }
            }
            return out
        case .table(let rows, let left, let pairs):
            let cells = rows.map { $0.map { box($0, size * 0.96, depth + 1) } }, cols = cells.map(\.count).max() ?? 0
            guard cols > 0 else { return BoardBox() }
            let widths = (0..<cols).map { c in cells.map { c < $0.count ? $0[c].width : 0 }.max() ?? 0 }
            let gap = size * (pairs ? 0.25 : 0.85)
            var out = BoardBox(), y: CGFloat = 0, before: CGFloat = 0
            for (i, cs) in cells.enumerated() {
                let up = max(size * 0.72, cs.map(\.up).max() ?? 0), down = max(size * 0.16, cs.map(\.down).max() ?? 0)
                if i > 0 { y += before + size * 0.38 + up }
                before = down
                var x: CGFloat = 0
                for (c, cell) in cs.enumerated() {
                    let free = widths[c] - cell.width
                    out.place(cell, x: x + (!left ? free / 2 : pairs && cs.count > 1 && c % 2 == 0 ? free : 0), y: y)
                    x += widths[c] + (pairs && c % 2 == 1 ? gap * 4 : gap)
                }
            }
            out.width = widths.reduce(0, +) + gap * CGFloat(cols - 1)
            // Mittig auf die Rechenachse
            let lift = (out.up - out.down) / 2 - axis(size)
            out.inks = out.inks.map { $0.moved(0, lift) }
            out.up -= lift; out.down += lift
            return out
        }
    }

    private static func row(_ a: [MathNode], _ size: CGFloat, _ depth: Int) -> BoardBox {
        var out = BoardBox()
        // Lose Klammern um Hohes („(\frac{a}{b})^2“) wachsen mit – sonst wirken sie verloren
        var fresh = true   // davor steht nichts, womit ein Minus rechnen könnte
        for n in a {
            var sign: Character?
            if case .op(let s) = n, s.count == 1 { sign = s.first }
            if case .script(.op(let s), _, _, _) = n, s.count == 1 { sign = s.first }
            let b = box(n, size, depth)
            guard let c = sign else { out.append(b, gap: { if case .name = n, out.width > 0 { return size * 0.12 }; return 0 }())
                fresh = false
                if case .name = n { out.width += size * 0.12 }
                if case .script(.name, _, _, _) = n { out.width += size * 0.14 }
                continue
            }
            if relations.contains(c) { out.append(b, gap: size * 0.26); out.width += size * 0.26; fresh = true }
            else if binaries.contains(c), !fresh { out.append(b, gap: size * 0.18); out.width += size * 0.18; fresh = true }
            else if big.contains(c) { out.append(b, gap: size * 0.1); out.width += size * 0.14; fresh = true }
            else if c == "," || c == ";" { out.append(b); out.width += size * 0.16; fresh = true }
            else { out.append(b); fresh = openers.contains(c) || (fresh && binaries.contains(c)) }
        }
        return out
    }

    private static func fence(_ s: String, up: CGFloat, down: CGFloat, _ size: CGFloat, left: Bool) -> BoardBox {
        guard up + down > size * 1.15 || up > size * 0.95 else { return glyph(s, size) }
        let top = -up - size * 0.08, low = down + size * 0.08, h = low - top, mid = (top + low) / 2, w = size * 0.3, d: CGFloat = left ? 1 : -1
        let far = left ? w : 0, near = left ? size * 0.05 : w - size * 0.05   // offene und geschlossene Seite
        var p: [[CGPoint]] = []
        switch s {
        case "(", ")":
            p = [(0...16).map { i in let f = CGFloat(i) / 16, bow = 1 - pow(2 * f - 1, 2); return CGPoint(x: far + (near - far) * bow, y: top + h * f) }]
        case "[", "]": p = [[CGPoint(x: far, y: top), CGPoint(x: near, y: top), CGPoint(x: near, y: low), CGPoint(x: far, y: low)]]
        case "⌊", "⌋": p = [[CGPoint(x: near, y: top), CGPoint(x: near, y: low), CGPoint(x: far, y: low)]]
        case "⌈", "⌉": p = [[CGPoint(x: far, y: top), CGPoint(x: near, y: top), CGPoint(x: near, y: low)]]
        case "{", "}":
            let c = (far + near) / 2, r = min(size * 0.22, h * 0.12)
            p = [[CGPoint(x: far, y: top), CGPoint(x: c + d * r * 0.2, y: top + r * 0.4), CGPoint(x: c, y: top + r), CGPoint(x: c, y: mid - r), CGPoint(x: near, y: mid),
                  CGPoint(x: c, y: mid + r), CGPoint(x: c, y: low - r), CGPoint(x: c + d * r * 0.2, y: low - r * 0.4), CGPoint(x: far, y: low)]]
        case "|": p = [[CGPoint(x: w / 2, y: top), CGPoint(x: w / 2, y: low)]]
        case "‖": p = [[CGPoint(x: w * 0.3, y: top), CGPoint(x: w * 0.3, y: low)], [CGPoint(x: w * 0.8, y: top), CGPoint(x: w * 0.8, y: low)]]
        case "⟨", "⟩": p = [[CGPoint(x: far, y: top), CGPoint(x: near, y: mid), CGPoint(x: far, y: low)]]
        default: return glyph(s, size)
        }
        return BoardBox(width: w, up: -top, down: low, inks: p.flatMap { BoardPen.stroke($0, width: pen(size)) })
    }
}
