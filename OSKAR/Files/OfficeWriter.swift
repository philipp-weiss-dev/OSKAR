import Foundation

/// Schreibt Word-, Excel- und PowerPoint-Dateien direkt (Office Open XML) – ohne Office und ohne Umweg über andere Apps.
enum OfficeWriter {
    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static let relNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let pkgRel = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let ctNS = "http://schemas.openxmlformats.org/package/2006/content-types"

    private static func rels(_ list: [(id: String, type: String, target: String, external: Bool)]) -> String {
        head + "<Relationships xmlns=\"\(pkgRel)\">" + list.map {
            "<Relationship Id=\"\($0.id)\" Type=\"\(relNS)/\($0.type)\" Target=\"\($0.target.xml)\"\($0.external ? " TargetMode=\"External\"" : "")/>"
        }.joined() + "</Relationships>"
    }
    private static func types(_ parts: [(String, String)]) -> String {
        head + "<Types xmlns=\"\(ctNS)\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>"
            + parts.map { "<Override PartName=\"\($0.0)\" ContentType=\"application/vnd.openxmlformats-officedocument.\($0.1)+xml\"/>" }.joined() + "</Types>"
    }

    // MARK: Word

    static func docx(_ blocks: [Markup.Block]) -> Data {
        var links: [String] = [], lists = 1 // Liste 1 = Aufzählungspunkte, jede nummerierte Liste bekommt eine eigene
        var starts: [Int] = [], open: [Int: Int] = [:]

        func runs(_ spans: [Markup.Span], bold: Bool = false) -> String {
            spans.map { s in
                if s.math { return MathNode.parse(s.text).word }
                var p = ""
                if s.link != nil { p += "<w:rStyle w:val=\"Hyperlink\"/>" }
                if s.code { p += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>" }
                if s.bold || bold { p += "<w:b/>" }
                if s.italic { p += "<w:i/>" }
                if s.strike { p += "<w:strike/>" }
                let body = s.text.replacingOccurrences(of: "\n", with: " ").components(separatedBy: "\u{2028}")
                    .map { "<w:t xml:space=\"preserve\">\($0.xml)</w:t>" }.joined(separator: "<w:br/>")
                let run = "<w:r>\(p.isEmpty ? "" : "<w:rPr>\(p)</w:rPr>")\(body)</w:r>"
                guard let l = s.link, l.range(of: #"^(https?|mailto|tel):"#, options: .regularExpression) != nil else { return run }
                links.append(l)
                return "<w:hyperlink r:id=\"link\(links.count)\">\(run)</w:hyperlink>"
            }.joined()
        }
        func para(_ inner: String, style: String? = nil, extra: String = "") -> String {
            let p = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + extra
            return "<w:p>\(p.isEmpty ? "" : "<w:pPr>\(p)</w:pPr>")\(inner)</w:p>"
        }
        func list(_ num: Int, _ level: Int) -> String { "<w:numPr><w:ilvl w:val=\"\(min(level, 8))\"/><w:numId w:val=\"\(num)\"/></w:numPr>" }
        func indent(_ level: Int) -> String { level > 0 ? "<w:ind w:left=\"\(level * 420)\"/>" : "" }

        var body = ""
        for b in blocks {
            switch b.kind {
            case .numbered, .bullet: open = open.filter { $0.key <= b.level }
            case .heading, .rule, .pageBreak: open = [:]
            default: if b.level == 0 { open = [:] }
            }
            switch b.kind {
            case .heading(let n, let s): body += para(runs(s), style: "Heading\(min(n, 4))")
            case .paragraph(let s): body += para(runs(s), extra: indent(b.level))
            case .bullet(let s): open[b.level] = nil; body += para(runs(s), style: "ListParagraph", extra: list(1, b.level))
            case .numbered(let n, let s):
                if open[b.level] == nil { lists += 1; starts.append(n); open[b.level] = lists }
                body += para(runs(s), style: "ListParagraph", extra: list(open[b.level]!, b.level))
            case .quote(let s): body += para(runs(s), style: "Quote")
            case .math(let m): body += "<w:p><w:pPr>\(indent(b.level))</w:pPr><m:oMathPara>\(MathNode.parse(m).word)</m:oMathPara></w:p>"
            case .code(let lang, let t):
                guard lang != "svg" else { body += para(runs([.init(text: "[Zeichnung – nur im PDF enthalten]", italic: true)])); continue }
                body += t.components(separatedBy: "\n").map { para("<w:r><w:t xml:space=\"preserve\">\($0.xml)</w:t></w:r>", style: "Code") }.joined()
            case .rule: body += para("", extra: "<w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BBBBBB\"/></w:pBdr>")
            case .pageBreak: body += para("<w:r><w:br w:type=\"page\"/></w:r>")
            case .image(let alt, let path): body += para(runs([.init(text: "[Bild: \(alt.isEmpty ? path : alt)]", italic: true)]))
            case .table(let rows, let align):
                let width = 9000 / max(1, align.count)
                body += "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"5000\" w:type=\"pct\"/></w:tblPr><w:tblGrid>"
                    + align.map { _ in "<w:gridCol w:w=\"\(width)\"/>" }.joined() + "</w:tblGrid>"
                    + rows.enumerated().map { r, row in
                        "<w:tr>\(r == 0 ? "<w:trPr><w:tblHeader/></w:trPr>" : "")" + row.enumerated().map { k, cell in
                            "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(r == 0 ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F0F2F5\"/>" : "")</w:tcPr>"
                                + para(runs(cell, bold: r == 0), extra: "<w:spacing w:before=\"40\" w:after=\"40\"/><w:jc w:val=\"\(align[k])\"/>") + "</w:tc>"
                        }.joined() + "</w:tr>"
                    }.joined() + "</w:tbl>" + para("")
            }
        }
        let ns = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"\(relNS)\" xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\""
        func style(_ id: String, _ name: String, _ p: String, _ r: String) -> String {
            "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/><w:basedOn w:val=\"Normal\"/><w:qFormat/><w:pPr>\(p)</w:pPr><w:rPr>\(r)</w:rPr></w:style>"
        }
        let styles = head + "<w:styles \(ns)><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:cs=\"Calibri\"/><w:sz w:val=\"22\"/><w:lang w:val=\"de-DE\"/></w:rPr></w:rPrDefault>"
            + "<w:pPrDefault><w:pPr><w:spacing w:after=\"120\" w:line=\"269\" w:lineRule=\"auto\"/></w:pPr></w:pPrDefault></w:docDefaults>"
            + "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
            + [(1, 34), (2, 28), (3, 24), (4, 22)].map { n, size in
                style("Heading\(n)", "heading \(n)", "<w:keepNext/><w:spacing w:before=\"\(n == 1 ? 320 : 240)\" w:after=\"100\"/><w:outlineLvl w:val=\"\(n - 1)\"/>", "<w:b/><w:sz w:val=\"\(size)\"/>")
            }.joined()
            + style("ListParagraph", "List Paragraph", "<w:spacing w:after=\"60\"/>", "") + style("Quote", "Quote", "<w:ind w:left=\"420\"/>", "<w:i/><w:color w:val=\"555555\"/>")
            + style("Code", "Code", "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F5F5F7\"/><w:spacing w:after=\"0\"/>", "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/><w:sz w:val=\"18\"/>")
            + "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:rPr><w:color w:val=\"0563C1\"/><w:u w:val=\"single\"/></w:rPr></w:style>"
            + "<w:style w:type=\"table\" w:styleId=\"TableGrid\"><w:name w:val=\"Table Grid\"/><w:tblPr><w:tblBorders>"
            + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFC4CC\"/>" }.joined()
            + "</w:tblBorders><w:tblCellMar><w:left w:w=\"100\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style></w:styles>"
        func abstract(_ id: Int, _ level: (Int) -> String) -> String {
            "<w:abstractNum w:abstractNumId=\"\(id)\"><w:multiLevelType w:val=\"hybridMultilevel\"/>" + (0..<9).map { l in
                "<w:lvl w:ilvl=\"\(l)\"><w:start w:val=\"1\"/>\(level(l))<w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\((l + 1) * 420)\" w:hanging=\"420\"/></w:pPr></w:lvl>"
            }.joined() + "</w:abstractNum>"
        }
        let numbering = head + "<w:numbering \(ns)>" + abstract(0) { "<w:numFmt w:val=\"bullet\"/><w:lvlText w:val=\"\($0 % 2 == 0 ? "•" : "–")\"/>" }
            + abstract(1) { "<w:numFmt w:val=\"decimal\"/><w:lvlText w:val=\"%\($0 + 1).\"/>" }
            + "<w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>" + starts.enumerated().map { k, start in
                "<w:num w:numId=\"\(k + 2)\"><w:abstractNumId w:val=\"1\"/>" + (0..<9).map { "<w:lvlOverride w:ilvl=\"\($0)\"><w:startOverride w:val=\"\(start)\"/></w:lvlOverride>" }.joined() + "</w:num>"
            }.joined() + "</w:numbering>"
        var z = ZipWriter()
        z.add("[Content_Types].xml", types([("/word/document.xml", "wordprocessingml.document.main"), ("/word/styles.xml", "wordprocessingml.styles"), ("/word/numbering.xml", "wordprocessingml.numbering")]))
        z.add("_rels/.rels", rels([("r1", "officeDocument", "word/document.xml", false)]))
        z.add("word/_rels/document.xml.rels", rels([("r1", "styles", "styles.xml", false), ("r2", "numbering", "numbering.xml", false)]
                                                   + links.enumerated().map { ("link\($0 + 1)", "hyperlink", $1, true) }))
        z.add("word/document.xml", head + "<w:document \(ns)><w:body>\(body)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1300\" w:right=\"1300\" w:bottom=\"1300\" w:left=\"1300\" w:header=\"700\" w:footer=\"700\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>")
        z.add("word/styles.xml", styles)
        z.add("word/numbering.xml", numbering)
        return z.data
    }

    // MARK: Excel

    struct Sheet { var name: String; var rows: [[String]] }

    /// Tabellen aus Markdown (Überschrift davor = Blattname) oder CSV.
    static func sheets(_ source: String) -> [Sheet] {
        var out: [Sheet] = [], title = ""
        for b in Markup.parse(source) {
            if case .heading(_, let s) = b.kind { title = Markup.plain(s) }
            if case .table(let rows, _) = b.kind { out.append(Sheet(name: title, rows: rows.map { $0.map(Markup.plain) })); title = "" }
        }
        if out.isEmpty {
            // CSV, mehrere Blätter durch „# Name“ getrennt
            var part = Sheet(name: "", rows: []), text = ""
            func close() { part.rows = csv(text); if !part.rows.isEmpty { out.append(part) }; text = "" }
            for line in source.components(separatedBy: "\n") {
                if line.hasPrefix("# ") { close(); part = Sheet(name: String(line.dropFirst(2)), rows: []) } else { text += line + "\n" }
            }
            close()
        }
        var used: Set<String> = []
        return out.enumerated().map { i, s in
            var n = String(s.name.map { "[]:*?/\\'".contains($0) ? " " : $0 }.prefix(28)).trimmingCharacters(in: .whitespaces)
            if n.isEmpty { n = "Tabelle \(i + 1)" }
            while !used.insert(n.lowercased()).inserted { n = String(n.prefix(24)) + " \(i + 1)" }
            return Sheet(name: n, rows: s.rows)
        }
    }

    static func csv(_ text: String) -> [[String]] {
        let t = text.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\r\n", with: "\n")
        guard !t.isEmpty else { return [] }
        let first = t.prefix { $0 != "\n" }
        let sep: Character = [Character("\t"), ";", ","].first { first.contains($0) } ?? ";"
        var rows: [[String]] = [[""]], quoted = false, prev: Character = "\n"
        for ch in t {
            if ch == "\"" {
                if !quoted, prev == "\"" { rows[rows.count - 1][rows.last!.count - 1].append("\"") } // "" → "
                quoted.toggle()
            } else if ch == sep, !quoted { rows[rows.count - 1].append("") }
            else if ch == "\n", !quoted { rows.append([""]) }
            else { rows[rows.count - 1][rows.last!.count - 1].append(ch) }
            prev = ch == "\"" && prev == "\"" && quoted ? " " : ch
        }
        return rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
    }

    static func column(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 { s = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + s; n = (n - 1) / 26 }
        return s
    }

    /// Zahl nur, wenn sie eindeutig eine ist: „0721“ und „1.2.2026“ bleiben Text, „12,5“ wird 12.5.
    static func number(_ s: String) -> (value: String, format: Int)? {
        var t = s.replacingOccurrences(of: "−", with: "-"), format = 0
        for (mark, f) in [("€", 2), ("%", 3)] where t.hasSuffix(mark) { t = String(t.dropLast()).trimmingCharacters(in: .whitespaces); format = f }
        if t.range(of: #"^-?\d{1,3}(\.\d{3})+(,\d+)?$"#, options: .regularExpression) != nil, t.contains(",") || t.filter({ $0 == "." }).count > 1 {
            t = t.replacingOccurrences(of: ".", with: "")
        }
        t = t.replacingOccurrences(of: ",", with: ".")
        guard t.count <= 15, t.range(of: #"^-?(0|[1-9]\d*)(\.\d+)?$"#, options: .regularExpression) != nil, let v = Double(t) else { return nil }
        return (format == 3 ? "\(v / 100)" : t, format)
    }

    static func xlsx(_ sheets: [Sheet]) -> Data {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        var z = ZipWriter()
        z.add("[Content_Types].xml", types([("/xl/workbook.xml", "spreadsheetml.sheet.main"), ("/xl/styles.xml", "spreadsheetml.styles")]
                                            + sheets.indices.map { ("/xl/worksheets/sheet\($0 + 1).xml", "spreadsheetml.worksheet") }))
        z.add("_rels/.rels", rels([("r1", "officeDocument", "xl/workbook.xml", false)]))
        z.add("xl/_rels/workbook.xml.rels", rels(sheets.indices.map { ("s\($0 + 1)", "worksheet", "worksheets/sheet\($0 + 1).xml", false) } + [("st", "styles", "styles.xml", false)]))
        z.add("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(relNS)\"><sheets>" + sheets.enumerated().map {
            "<sheet name=\"\($1.name.xml)\" sheetId=\"\($0 + 1)\" r:id=\"s\($0 + 1)\"/>" }.joined() + "</sheets><calcPr calcId=\"191029\" fullCalcOnLoad=\"1\"/></workbook>")
        z.add("xl/styles.xml", head + "<styleSheet xmlns=\"\(main)\"><numFmts count=\"1\"><numFmt numFmtId=\"164\" formatCode=\"#,##0.00\\ &quot;€&quot;\"/></numFmts>"
              + "<fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><name val=\"Calibri\"/></font></fonts>"
              + "<fills count=\"3\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill><fill><patternFill patternType=\"solid\"><fgColor rgb=\"FFF0F2F5\"/></patternFill></fill></fills>"
              + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf/></cellStyleXfs>"
              + "<cellXfs count=\"4\"><xf/><xf fontId=\"1\" fillId=\"2\" applyFont=\"1\" applyFill=\"1\"/><xf numFmtId=\"164\" applyNumberFormat=\"1\"/><xf numFmtId=\"10\" applyNumberFormat=\"1\"/></cellXfs></styleSheet>")
        for (i, s) in sheets.enumerated() {
            let n = s.rows.map(\.count).max() ?? 0
            let cols = (0..<n).map { c in
                let w = min(60, max(9, (s.rows.map { c < $0.count && !$0[c].hasPrefix("=") ? $0[c].count : 0 }.max() ?? 0) + 3))
                return "<col min=\"\(c + 1)\" max=\"\(c + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
            }.joined()
            let rows = s.rows.enumerated().map { r, row in
                "<row r=\"\(r + 1)\">" + row.enumerated().map { c, v in
                    let at = "r=\"\(column(c))\(r + 1)\""
                    if v.isEmpty { return "" }
                    if r > 0, v.hasPrefix("="), v.count > 1 { return "<c \(at)><f>\(String(v.dropFirst()).xml)</f></c>" }
                    if r > 0, let x = number(v) { return "<c \(at) s=\"\(x.format)\"><v>\(x.value)</v></c>" }
                    return "<c \(at) s=\"\(r == 0 ? 1 : 0)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(v.xml)</t></is></c>"
                }.joined() + "</row>"
            }.joined()
            z.add("xl/worksheets/sheet\(i + 1).xml", head + "<worksheet xmlns=\"\(main)\"><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
                  + (n > 0 ? "<cols>\(cols)</cols>" : "") + "<sheetData>\(rows)</sheetData></worksheet>")
        }
        return z.data
    }

    // MARK: PowerPoint

    struct Slide { var title: [Markup.Span]; var blocks: [Markup.Block] = [] }

    /// Jede Überschrift erster oder zweiter Ebene (oder ---) beginnt eine Folie.
    static func slides(_ source: String) -> [Slide] {
        var out: [Slide] = []
        for b in Markup.parse(source) {
            switch b.kind {
            case .heading(let n, let s) where n <= 2:
                if let l = out.last, l.title.isEmpty, l.blocks.isEmpty { out[out.count - 1].title = s } else { out.append(Slide(title: s)) }
            case .rule, .pageBreak: out.append(Slide(title: []))
            default:
                if out.isEmpty { out.append(Slide(title: [])) }
                out[out.count - 1].blocks.append(b)
            }
        }
        return out.filter { !$0.title.isEmpty || !$0.blocks.isEmpty }
    }

    static func pptx(_ slides: [Slide]) -> Data {
        let ns = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(relNS)\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
        let w = 12_192_000, h = 6_858_000, side = 760_000
        func runs(_ s: [Markup.Span], _ size: Int, bold: Bool = false) -> String {
            s.map { x in
                "<a:r><a:rPr lang=\"de-DE\" sz=\"\(size)\"\(x.bold || bold ? " b=\"1\"" : "")\(x.italic ? " i=\"1\"" : "") dirty=\"0\">\(x.code ? "<a:latin typeface=\"Menlo\"/>" : "")</a:rPr><a:t>\(x.plain.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\u{2028}", with: " ").xml)</a:t></a:r>"
            }.joined()
        }
        func shape(_ id: Int, _ name: String, _ ph: String, _ y: Int, _ height: Int, _ anchor: String, _ text: String) -> String {
            "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr/><p:nvPr>\(ph)</p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"\(side)\" y=\"\(y)\"/><a:ext cx=\"\(w - 2 * side)\" cy=\"\(height)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>"
                + "<p:txBody><a:bodyPr wrap=\"square\" anchor=\"\(anchor)\"><a:normAutofit/></a:bodyPr><a:lstStyle/>\(text.isEmpty ? "<a:p/>" : text)</p:txBody></p:sp>"
        }
        let group = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"
        let titlePh = "<p:ph type=\"title\"/>", bodyPh = "<p:ph type=\"body\" idx=\"1\"/>"
        func slide(_ s: Slide) -> String {
            // Viel Text → kleiner, damit er auf die Folie passt
            let weight = s.blocks.reduce(0) { sum, b in
                switch b.kind {
                case .table: return sum
                case .paragraph(let t), .bullet(let t), .numbered(_, let t), .quote(let t), .heading(_, let t): return sum + 1 + Markup.plain(t).count / 70
                case .code(_, let t): return sum + t.components(separatedBy: "\n").count
                default: return sum + 1
                }
            }
            let size = weight <= 7 ? 2400 : weight <= 10 ? 2000 : weight <= 14 ? 1600 : 1200
            var text = "", tables: [[[[Markup.Span]]]] = []
            for b in s.blocks {
                let gap = "<a:spcBef><a:spcPts val=\"\(size / 3)\"/></a:spcBef>"
                func p(_ spans: [Markup.Span], mark: String? = nil, bold: Bool = false) {
                    let left = (mark == nil ? 0 : 340_000) + b.level * 380_000
                    text += "<a:p><a:pPr marL=\"\(left)\" indent=\"\(mark == nil ? 0 : -340_000)\">\(gap)\(mark ?? "<a:buNone/>")</a:pPr>\(runs(spans, b.level > 0 ? size * 85 / 100 : size, bold: bold))</a:p>"
                }
                switch b.kind {
                case .heading(_, let t): p(t, bold: true)
                case .paragraph(let t), .quote(let t): p(t)
                case .bullet(let t): p(t, mark: "<a:buFont typeface=\"Arial\"/><a:buChar char=\"•\"/>")
                case .numbered(let n, let t): p(t, mark: "<a:buFont typeface=\"+mj-lt\"/><a:buAutoNum type=\"arabicPeriod\" startAt=\"\(max(1, n))\"/>")
                case .math(let m): p([.init(text: m, math: true)])
                case .code(let l, let t): if l != "svg" { t.components(separatedBy: "\n").forEach { p([.init(text: $0, code: true)]) } }
                case .image(let alt, _): p([.init(text: "[Bild: \(alt)]", italic: true)])
                case .table(let rows, _): tables.append(rows)
                case .rule, .pageBreak: break
                }
            }
            let top = s.title.isEmpty ? 500_000 : 1_650_000, room = h - top - 450_000
            // Nur ein Titel → Titelfolie, mittig
            if s.blocks.isEmpty { return shape(2, "Titel", titlePh, 2_300_000, 2_000_000, "ctr", "<a:p><a:pPr algn=\"ctr\"/>\(runs(s.title, 4400, bold: true))</a:p>") }
            var out = s.title.isEmpty ? "" : shape(2, "Titel", titlePh, 420_000, 1_100_000, "ctr", "<a:p>\(runs(s.title, 3400, bold: true))</a:p>")
            let textRoom = tables.isEmpty ? room : text.isEmpty ? 0 : room * 2 / 5
            if textRoom > 0 { out += shape(3, "Inhalt", bodyPh, top, textRoom, "t", text) }
            var y = top + textRoom
            for (k, rows) in tables.enumerated() {
                let n = rows.map(\.count).max() ?? 1, share = (room - textRoom) / tables.count, rh = min(480_000, share / max(1, rows.count)), cw = (w - 2 * side) / max(1, n)
                let fs = rows.count > 12 ? 1000 : rows.count > 7 ? 1400 : 1800
                out += "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(10 + k)\" name=\"Tabelle \(k + 1)\"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x=\"\(side)\" y=\"\(y)\"/><a:ext cx=\"\(cw * n)\" cy=\"\(rh * rows.count)\"/></p:xfrm>"
                    + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl><a:tblPr firstRow=\"1\"/><a:tblGrid>" + (0..<n).map { _ in "<a:gridCol w=\"\(cw)\"/>" }.joined() + "</a:tblGrid>"
                    + rows.enumerated().map { r, row in
                        "<a:tr h=\"\(rh)\">" + (0..<n).map { c in
                            let line = ["L", "R", "T", "B"].map { "<a:ln\($0) w=\"6350\"><a:solidFill><a:srgbClr val=\"BFC4CC\"/></a:solidFill></a:ln\($0)>" }.joined()
                            return "<a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p>\(runs(c < row.count ? row[c] : [], fs, bold: r == 0))</a:p></a:txBody><a:tcPr anchor=\"ctr\">\(line)\(r == 0 ? "<a:solidFill><a:srgbClr val=\"E8ECF3\"/></a:solidFill>" : "<a:noFill/>")</a:tcPr></a:tc>"
                        }.joined() + "</a:tr>"
                    }.joined() + "</a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
                y += share
            }
            return out
        }
        let map = "bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\""
        let master = shape(2, "Titel", titlePh, 420_000, 1_100_000, "ctr", "") + shape(3, "Inhalt", bodyPh, 1_650_000, h - 2_100_000, "t", "")
        let line = "<a:ln w=\"6350\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>", fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>", fx = "<a:effectStyle><a:effectLst/></a:effectStyle>"
        let font = "<a:latin typeface=\"Calibri\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
        let colors = [("dk2", "1F2A44"), ("lt2", "EEF1F6"), ("accent1", "2F6FDE"), ("accent2", "E4722B"), ("accent3", "3A9D5D"), ("accent4", "8C5BD6"), ("accent5", "D14B64"), ("accent6", "2BA6B8"), ("hlink", "0563C1"), ("folHlink", "954F72")]
        var z = ZipWriter()
        z.add("[Content_Types].xml", types([("/ppt/presentation.xml", "presentationml.presentation.main"), ("/ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster"),
                                            ("/ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout"), ("/ppt/theme/theme1.xml", "theme")]
                                           + slides.indices.map { ("/ppt/slides/slide\($0 + 1).xml", "presentationml.slide") }))
        z.add("_rels/.rels", rels([("r1", "officeDocument", "ppt/presentation.xml", false)]))
        z.add("ppt/_rels/presentation.xml.rels", rels([("m1", "slideMaster", "slideMasters/slideMaster1.xml", false), ("t1", "theme", "theme/theme1.xml", false)]
                                                      + slides.indices.map { ("s\($0 + 1)", "slide", "slides/slide\($0 + 1).xml", false) }))
        z.add("ppt/presentation.xml", head + "<p:presentation \(ns)><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"m1\"/></p:sldMasterIdLst><p:sldIdLst>"
              + slides.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"s\($0 + 1)\"/>" }.joined() + "</p:sldIdLst><p:sldSz cx=\"\(w)\" cy=\"\(h)\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>")
        z.add("ppt/slideMasters/_rels/slideMaster1.xml.rels", rels([("l1", "slideLayout", "../slideLayouts/slideLayout1.xml", false), ("t1", "theme", "../theme/theme1.xml", false)]))
        z.add("ppt/slideMasters/slideMaster1.xml", head + "<p:sldMaster \(ns)><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\(group)\(master)</p:spTree></p:cSld><p:clrMap \(map)/>"
              + "<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"l1\"/></p:sldLayoutIdLst></p:sldMaster>")
        z.add("ppt/slideLayouts/_rels/slideLayout1.xml.rels", rels([("m1", "slideMaster", "../slideMasters/slideMaster1.xml", false)]))
        z.add("ppt/slideLayouts/slideLayout1.xml", head + "<p:sldLayout \(ns) type=\"obj\"><p:cSld name=\"Titel und Inhalt\"><p:spTree>\(group)\(master)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>")
        z.add("ppt/theme/theme1.xml", head + "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"OSKAR\"><a:themeElements><a:clrScheme name=\"OSKAR\"><a:dk1><a:srgbClr val=\"14171F\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1>"
              + colors.map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined() + "</a:clrScheme><a:fontScheme name=\"OSKAR\"><a:majorFont>\(font)</a:majorFont><a:minorFont>\(font)</a:minorFont></a:fontScheme>"
              + "<a:fmtScheme name=\"OSKAR\"><a:fillStyleLst>\(fill)\(fill)\(fill)</a:fillStyleLst><a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst><a:effectStyleLst>\(fx)\(fx)\(fx)</a:effectStyleLst><a:bgFillStyleLst>\(fill)\(fill)\(fill)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>")
        for (i, s) in slides.enumerated() {
            z.add("ppt/slides/_rels/slide\(i + 1).xml.rels", rels([("l1", "slideLayout", "../slideLayouts/slideLayout1.xml", false)]))
            z.add("ppt/slides/slide\(i + 1).xml", head + "<p:sld \(ns)><p:cSld><p:spTree>\(group)\(slide(s))</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>")
        }
        return z.data
    }
}
