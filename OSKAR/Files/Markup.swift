import Foundation

/// Markdown mit Formeln ($…$, $$…$$) als Bausteine – Grundlage für PDF, Word, PowerPoint und Excel.
enum Markup {
    struct Span: Equatable {
        var text: String
        var bold = false, italic = false, code = false, strike = false
        var link: String?
        /// `text` ist eine LaTeX-Formel.
        var math = false
        var plain: String { math ? MathNode.parse(text).plain : text }
    }
    enum Kind: Equatable {
        case heading(Int, [Span]), paragraph([Span]), bullet([Span]), numbered(Int, [Span]), quote([Span])
        case table([[[Span]]], [String]), code(String, String), math(String), rule, pageBreak, image(String, String)
    }
    struct Block: Equatable { var kind: Kind; var level = 0 }

    static func plain(_ s: [Span]) -> String { s.map(\.plain).joined() }

    // MARK: Blöcke

    static func parse(_ source: String) -> [Block] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [Block] = [], text: [String] = [], textLevel = 0, i = 0
        /// Einrückungen der offenen Listenebenen
        var indents: [Int] = []
        func flush() {
            guard !text.isEmpty else { return }
            out.append(Block(kind: .paragraph(spans(text.joined(separator: "\n"))), level: textLevel))
            text = []
        }
        func matches(_ s: String, _ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
        func level(_ indent: Int) -> Int { indents.lastIndex { $0 < indent }.map { $0 + 1 } ?? 0 }

        while i < lines.count {
            let line = lines[i], t = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            i += 1
            if t.isEmpty { flush(); continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                var body: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                i += 1
                out.append(Block(kind: .code(t.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased(), body.joined(separator: "\n")), level: level(indent)))
                continue
            }
            if let (open, close) = [("$$", "$$"), ("\\[", "\\]")].first(where: { t.hasPrefix($0.0) }) {
                var body = String(t.dropFirst(2))
                var rest = ""
                while body.range(of: close) == nil, i < lines.count { body += "\n" + lines[i]; i += 1 }
                if let r = body.range(of: close) { rest = String(body[r.upperBound...]).trimmingCharacters(in: .whitespaces); body = String(body[..<r.lowerBound]) }
                // „$$…$$ und weiter im Satz“ bleibt ein Absatz
                if rest.count > 2 { text.append(open + body + close + " " + rest); continue }
                flush()
                out.append(Block(kind: .math(body + (rest.isEmpty ? "" : "\\text{\(rest)}")), level: level(indent)))
                continue
            }
            if let m = matches(t, #"^\\begin\{(align|equation|gather|cases|multline)\*?\}"#) {
                flush()
                var body = t
                while !body.contains("\\end{\(m[1])"), i < lines.count { body += "\n" + lines[i]; i += 1 }
                out.append(Block(kind: .math(body), level: level(indent)))
                continue
            }
            if let m = matches(t, #"^(#{1,6})\s+(.*?)\s*#*$"#) {
                flush(); indents = []
                out.append(Block(kind: .heading(m[1].count, spans(m[2])))); continue
            }
            if ["\\newpage", "\\pagebreak", "<!-- pagebreak -->", "<pagebreak>"].contains(t.lowercased()) { flush(); out.append(Block(kind: .pageBreak)); continue }
            if matches(t, #"^([-*_])(\s*\1){2,}$"#) != nil { flush(); indents = []; out.append(Block(kind: .rule)); continue }
            if t.contains("|"), i < lines.count, matches(lines[i], #"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#) != nil, lines[i].contains("-"), cells(t).count == cells(lines[i]).count {
                flush()
                let align = cells(lines[i]).map { $0.hasPrefix(":") && $0.hasSuffix(":") ? "center" : $0.hasSuffix(":") ? "right" : "left" }
                var rows = [cells(t).map(spans)]
                i += 1
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    let r = cells(lines[i]).map(spans)
                    rows.append((0..<align.count).map { $0 < r.count ? r[$0] : [] })
                    i += 1
                }
                out.append(Block(kind: .table(rows, align), level: level(indent)))
                continue
            }
            if let m = matches(t, #"^(?:([-*+•])|(\d{1,4})[.)])\s+(.*)$"#) {
                flush()
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                let body = spans(m[3])
                out.append(Block(kind: m[2].isEmpty ? .bullet(body) : .numbered(Int(m[2]) ?? 1, body), level: indents.count - 1))
                continue
            }
            if t.hasPrefix(">") { flush(); out.append(Block(kind: .quote(spans(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))))); continue }
            if let m = matches(t, #"^!\[([^\]]*)\]\(<?([^)>]+)>?\)$"#) { flush(); out.append(Block(kind: .image(m[1], m[2]))); continue }
            if indent == 0, text.isEmpty { indents = i >= 2 && !lines[i - 2].trimmingCharacters(in: .whitespaces).isEmpty ? indents : [] }
            // Zeile gehört ohne Leerzeile noch zum Listenpunkt darüber
            if text.isEmpty, indent > 0 || !indents.isEmpty, i >= 2, !lines[i - 2].trimmingCharacters(in: .whitespaces).isEmpty, let last = out.last {
                switch last.kind {
                case .bullet(let s): out[out.count - 1].kind = .bullet(s + [Span(text: "\n")] + spans(t)); continue
                case .numbered(let n, let s): out[out.count - 1].kind = .numbered(n, s + [Span(text: "\n")] + spans(t)); continue
                default: break
                }
            }
            if text.isEmpty { textLevel = level(indent) }
            text.append(t + (line.hasSuffix("  ") ? "\u{2028}" : ""))
        }
        flush()
        return out
    }

    /// Zellen einer Tabellenzeile; | in Formeln, Code und nach \ trennt nicht.
    static func cells(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)[...]
        if s.hasPrefix("|") { s = s.dropFirst() }
        var out = [""], math = false, code = false, escaped = false
        for ch in s {
            if escaped { out[out.count - 1] += (ch == "|" && !math ? "" : "\\") + String(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "`" { code.toggle() }
            if ch == "$", !code { math.toggle() }
            if ch == "|", !math, !code { out.append("") } else { out[out.count - 1].append(ch) }
        }
        if escaped { out[out.count - 1] += "\\" }
        if math { // ungerade viele $: waren Preise, keine Formeln
            out = s.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        }
        out = out.map { $0.trimmingCharacters(in: .whitespaces) }
        if out.count > 1, out.last == "" { out.removeLast() }
        return out
    }

    // MARK: Im Text

    static func spans(_ source: String) -> [Span] {
        let c = Array(source)
        var out: [Span] = [], style = Span(text: ""), buffer = "", i = 0
        func flush() { if !buffer.isEmpty { var s = style; s.text = buffer; out.append(s); buffer = "" } }
        func find(_ mark: String, from: Int) -> Int? {
            let m = Array(mark)
            var j = from
            while j + m.count <= c.count { if Array(c[j..<(j + m.count)]) == m, c[j - 1] != "\\" || mark.hasPrefix("\\") { return j }; j += 1 }
            return nil
        }
        func at(_ s: String) -> Bool { let m = Array(s); return i + m.count <= c.count && Array(c[i..<(i + m.count)]) == m }
        func math(_ a: Int, _ b: Int, _ next: Int) { flush(); var s = style; s.text = String(c[a..<b]); s.math = true; out.append(s); i = next }
        while i < c.count {
            let ch = c[i]
            if at("\\("), let e = find("\\)", from: i + 2) { math(i + 2, e, e + 2); continue }
            if ch == "\\", i + 1 < c.count, "\\`*_{}[]()#+-.!|$~>".contains(c[i + 1]) { buffer.append(c[i + 1]); i += 2; continue }
            if ch == "`", let e = find("`", from: i + 1) { flush(); var s = style; s.text = String(c[(i + 1)..<e]); s.code = true; out.append(s); i = e + 1; continue }
            if at("$$"), let e = find("$$", from: i + 2) { math(i + 2, e, e + 2); continue }
            // Wie in Pandoc: „kostet $5 oder $6“ ist keine Formel
            if ch == "$", i + 1 < c.count, !c[i + 1].isWhitespace, let e = find("$", from: i + 1), e > i + 1, !c[e - 1].isWhitespace,
               e + 1 >= c.count || !c[e + 1].isNumber { math(i + 1, e, e + 1); continue }
            if at("**") || at("__"), ch == "*" || !(i > 0 && c[i - 1].isLetter) || style.bold, style.bold || find(String(repeating: ch, count: 2), from: i + 2) != nil {
                flush(); style.bold.toggle(); i += 2; continue
            }
            if at("~~"), style.strike || find("~~", from: i + 2) != nil { flush(); style.strike.toggle(); i += 2; continue }
            if ch == "*" || ch == "_" {
                let before = i > 0 ? c[i - 1] : " ", after = i + 1 < c.count ? c[i + 1] : " "
                let opens = !style.italic && !after.isWhitespace && !(ch == "_" && (before.isLetter || before.isNumber)) && find(String(ch), from: i + 1) != nil
                let closes = style.italic && !before.isWhitespace && !(ch == "_" && (after.isLetter || after.isNumber))
                if opens || closes { flush(); style.italic.toggle(); i += 1; continue }
            }
            if ch == "[", let e = find("](", from: i + 1), let z = find(")", from: e + 2), !c[i..<e].contains("\n") {
                flush()
                var s = style; s.text = String(c[(i + 1)..<e]); s.link = String(c[(e + 2)..<z]); out.append(s)
                i = z + 1; continue
            }
            if at("<br>") { buffer.append("\u{2028}"); i += 4; continue }
            buffer.append(ch); i += 1
        }
        flush()
        return out
    }

    // MARK: HTML

    static func html(_ blocks: [Block]) -> String {
        blocks.map { b in
            let pad = b.level > 0 ? " style=\"margin-left:\(Double(b.level) * 1.7)em\"" : ""
            func item(_ mark: String, _ s: [Span]) -> String {
                "<div class=\"li\" style=\"margin-left:\(Double(b.level) * 1.7)em\"><span>\(mark)</span><div>\(html(s))</div></div>"
            }
            switch b.kind {
            case .heading(let n, let s): return "<h\(n)>\(html(s))</h\(n)>"
            case .paragraph(let s): return "<p\(pad)>\(html(s))</p>"
            case .bullet(let s): return item(b.level % 2 == 0 ? "•" : "–", s)
            case .numbered(let n, let s): return item("\(n).", s)
            case .quote(let s): return "<blockquote>\(html(s))</blockquote>"
            case .rule: return "<hr>"
            case .pageBreak: return "<div style=\"break-after:page\"></div>"
            case .math(let m): return "<div class=\"math\"\(pad)>\(MathNode.parse(m).mathML(display: true))</div>"
            case .code(let lang, let body):
                return lang == "svg" ? "<figure>\(body)</figure>" : "<pre\(pad)>\(body.xml)</pre>"
            case .image(let alt, let path):
                guard let src = imageData(path) else { return "<p><em>[Bild nicht gefunden: \((alt.isEmpty ? path : alt).xml)]</em></p>" }
                return "<figure><img src=\"\(src)\">\(alt.isEmpty ? "" : "<figcaption>\(alt.xml)</figcaption>")</figure>"
            case .table(let rows, let align):
                return "<table\(pad)>" + rows.enumerated().map { r, row in
                    "<tr>" + row.enumerated().map { k, cell in "<\(r == 0 ? "th" : "td") style=\"text-align:\(align[k])\">\(html(cell))</\(r == 0 ? "th" : "td")>" }.joined() + "</tr>"
                }.joined() + "</table>"
            }
        }.joined(separator: "\n")
    }

    static func html(_ spans: [Span]) -> String {
        spans.map { s in
            if s.math { return MathNode.parse(s.text).mathML(display: false) }
            var t = s.text.xml.replacingOccurrences(of: "\u{2028}", with: "<br>")
            if s.code { t = "<code>\(t)</code>" }
            if s.bold { t = "<strong>\(t)</strong>" }
            if s.italic { t = "<em>\(t)</em>" }
            if s.strike { t = "<s>\(t)</s>" }
            if let l = s.link, l.range(of: #"^(https?|mailto|tel):"#, options: .regularExpression) != nil { t = "<a href=\"\(l.xml)\">\(t)</a>" }
            return t
        }.joined()
    }

    /// Bilder werden eingebettet; geladen wird nur vom eigenen Mac, nie aus dem Netz.
    private static func imageData(_ path: String) -> String? {
        if path.hasPrefix("data:image/") { return path.xml }
        return embed(path).flatMap { $0.hasPrefix("data:image/") ? $0 : nil }
    }

    /// Bild- oder Schriftdatei vom Mac als data:-Adresse; nil, wenn es sie nicht gibt.
    static func embed(_ path: String) -> String? {
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "heic": "image/heic", "webp": "image/webp", "avif": "image/avif", "svg": "image/svg+xml",
                     "woff2": "font/woff2", "woff": "font/woff", "ttf": "font/ttf", "otf": "font/otf"]
        let plain = path.removingPercentEncoding ?? path
        var url: URL?
        #if os(macOS)
        if path.hasPrefix("http") { url = PageExtract.saved(path) }
        else if path.hasPrefix("file:") { url = URL(string: path) ?? URL(fileURLWithPath: String(plain.dropFirst(7))) }
        else { url = (try? MacFiles.existing(path)) ?? (try? MacFiles.existing(plain)) ?? PageExtract.saved((plain as NSString).lastPathComponent.lowercased()) }
        #else
        if !path.hasPrefix("http") { url = path.hasPrefix("file:") ? URL(string: path) : URL(fileURLWithPath: (plain as NSString).expandingTildeInPath) }
        #endif
        guard let url, let type = types[url.pathExtension.lowercased()], let d = try? Data(contentsOf: url), d.count < 40_000_000 else { return nil }
        return "data:\(type);base64,\(d.base64EncodedString())"
    }
}
