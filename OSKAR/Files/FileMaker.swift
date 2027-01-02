#if os(macOS)
import AppKit
import PDFKit
import WebKit

/// Werkzeug `create_file`: OSKAR schreibt selbst Dateien – PDF, Word, Excel, PowerPoint, Bilder und alles Textartige.
/// Überschreibt nie etwas, schreibt nur in den Benutzerordner und nie an versteckte Orte oder in die Library.
@MainActor
enum FileMaker {
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    static let description = "Erstellt eine Datei und öffnet sie: PDF, Word (docx), Excel (xlsx), PowerPoint (pptx), Bild (png), rtf, html, md, txt, csv, json, ics, vcf, Quellcode – "
        + "alles, was sich schreiben lässt. IMMER hiermit statt über Apps, AppleScript, Drucken oder Shell. Die Endung in name bestimmt das Format. "
        + "Den vollständigen, fertigen Inhalt schreibst du in content: bei pdf, docx, pptx und png als Markdown mit Überschriften, Listen, Tabellen und Formeln in LaTeX ($…$ im Satz, $$…$$ abgesetzt). "
        + "Bei pdf und png geht statt Markdown auch gestaltetes HTML mit CSS (Flyer, Bewerbung, Zeugnis; ohne Skripte und Netz; randlos mit @page{margin:0}). Bilder, Logos und Schriftdateien vom Mac bindest du mit ihrem Pfad ein: <img src=\"~/Downloads/logo.png\">, url(~/Downloads/schrift.woff2) oder in Markdown ![](Pfad); aus dem Netz erst mit browser save holen. Echte Logos nie nachzeichnen. Zeichnungen und Diagramme als ```svg-Block. "
        + "pptx: jede #- oder ##-Überschrift ist eine Folie. xlsx: Markdown-Tabellen oder CSV, je Tabelle ein Blatt, Überschrift davor = Blattname, Zahlen ohne Tausenderpunkte, Formeln wie =SUM(B2:B5) auf Englisch. "
        + "Sehr langes in mehreren Aufrufen mit gleichem name und more:true, beim letzten ohne more. Vorhandene Dateien werden nie überschrieben."

    /// Noch unvollständige Dateien (more: true) – je Name der bisherige Inhalt.
    private static var drafts: [String: String] = [:]
    static func newTurn() { drafts = [:] }

    static func run(_ input: JSON) async throws -> String {
        guard let raw = input["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw Problem("name oder content fehlt – vielleicht wurde der Aufruf abgeschnitten. Schick den Inhalt in kürzeren Teilen mit more:true.")
        }
        var name = (raw as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        if (name as NSString).pathExtension.isEmpty, let f = input["format"]?.string, !f.isEmpty { name += "." + f.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty, name.count > ext.count + 1 else { throw Problem("name braucht eine Endung, z. B. „Musterlösung.pdf“.") }
        var content = input["content"]?.string ?? ""
        if input["more"]?.bool == true {
            guard !content.isEmpty else { throw Problem("content fehlt.") }
            drafts[name, default: ""] += content
            return "Teil gemerkt (\(drafts[name]!.count) Zeichen). Die Datei gibt es noch NICHT – schick den Rest mit demselben name, beim letzten Teil ohne more."
        }
        content = (drafts[name] ?? "") + content
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem("content fehlt – schreib den vollständigen Inhalt der Datei hinein.") }
        // Platzhalter für Zugangsdaten gehören in keine Datei
        guard !Secrets.containsPlaceholder(content) else { throw Problem("Der Inhalt enthält einen Platzhalter ⟨geheim:N⟩. Zugangsdaten schreibt OSKAR in keine Datei.") }

        var folder = try folder(input["folder"]?.string), mayOpen = input["open"]?.bool != false
        #if DEBUG
        if let test = FilesSelfTest.folder { folder = test; mayOpen = false }
        #endif
        if isHTML(content) { content = try embedded(content, strict: ["pdf", "png", "jpg", "jpeg"].contains(ext)) }
        let data = try await render(content, ext: ext, title: (name as NSString).deletingPathExtension)
        try Task.checkCancellation()
        let url = try save(data, name: name, in: folder)
        drafts[name] = nil
        let shown = mayOpen && opens.contains(ext)
        if shown { NSWorkspace.shared.open(url) }
        var facts = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        if ext == "pdf", let n = PDFDocument(url: url)?.pageCount { facts += ", \(n) Seite(n)" }
        return "Erstellt und geprüft: \(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) (\(facts))\(shown ? ", für den Nutzer geöffnet" : ""). "
            + "Nicht noch einmal anlegen oder nachprüfen; sag dem Nutzer kurz, was drinsteht und wo die Datei liegt."
    }

    /// Nur Formate, die beim Öffnen nichts ausführen – Skripte und Kalendereinträge bleiben liegen.
    private static let opens: Set<String> = ["pdf", "docx", "xlsx", "pptx", "rtf", "png", "jpg", "jpeg", "txt", "md", "csv"]
    private static let binary: Set<String> = ["doc", "xls", "ppt", "pages", "numbers", "key", "odt", "ods", "odp", "epub", "zip", "app", "dmg", "pkg", "exe", "mp3", "m4a", "wav", "aiff",
                                              "mp4", "mov", "gif", "heic", "webp", "tiff", "psd", "ai", "indd", "sqlite", "db", "mobileconfig", "terminal", "webloc", "fileloc", "inetloc", "workflow"]

    // MARK: Ort

    private static func folder(_ wish: String?) throws -> URL {
        let w = wish?.trimmingCharacters(in: .whitespaces) ?? ""
        let url = try MacFiles.root(w.isEmpty ? "downloads" : w)
        guard allowed(url) else { throw Problem("Dort legt OSKAR keine Dateien an. Nimm downloads, dokumente, schreibtisch oder einen eigenen Ordner.") }
        return url
    }
    static func allowed(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path == home || path.hasPrefix(home + "/") else { return false }
        let rest = path.dropFirst(home.count)
        if rest.hasPrefix("/Library/Mobile Documents/com~apple~CloudDocs") { return !rest.contains("/.") }
        return !rest.contains("/.") && rest != "/Library" && !rest.hasPrefix("/Library/")
    }
    private static func save(_ data: Data, name: String, in folder: URL) throws -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for n in 1...500 {
            let url = folder.appendingPathComponent(n == 1 ? name : "\(stem) \(n).\(ext)")
            do { try data.write(to: url, options: .withoutOverwriting); return url }
            catch let e as CocoaError where e.code == .fileWriteFileExists { continue }
        }
        throw Problem("Es gibt schon zu viele Dateien mit diesem Namen.")
    }

    // MARK: Bilder und Schriften im HTML

    /// Bettet Dateien vom Mac (Bilder, Schriften) direkt ins HTML ein. Geladen wird nie aus dem Netz; was browser save schon geholt hat,
    /// wird auch unter seiner Webadresse gefunden. `strict`: Fehlt etwas, entsteht keine Datei mit Lücken, sondern eine klare Meldung.
    static func embedded(_ html: String, strict: Bool) throws -> String {
        var out = html, missing: [String] = []
        for pattern in [#"(?is)<(?:img|image|source|input)\b[^>]*?\s(?:src|href|xlink:href)\s*=\s*(["'])(.*?)\1"#, #"(?is)\burl\(\s*(["']|&quot;|)(.*?)\1\s*\)"#] {
            let re = try NSRegularExpression(pattern: pattern)
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let r = Range(m.range(at: 2), in: out) else { continue }
                let raw = out[r].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&amp;", with: "&")
                guard !raw.isEmpty, !raw.hasPrefix("data:"), !raw.hasPrefix("#") else { continue }
                if let d = Markup.embed(raw) { out.replaceSubrange(r, with: d) } else { missing.append(raw) }
            }
        }
        if strict, !missing.isEmpty {
            throw Problem("Nicht erstellt, diese Bilder oder Schriften fehlen: \(Set(missing).sorted().prefix(8).joined(separator: ", ")). "
                + "Aus dem Netz holst du sie mit browser save (url = Adresse), dann setzt du den gemeldeten Pfad ein. Liegt die Datei auf dem Mac, such den richtigen Pfad mit mac_files find.")
        }
        // srcset hätte Vorrang vor dem eingebetteten Bild und zeigt ins Netz
        return out.replacingOccurrences(of: #"(?is)(<(?:img|source)\b[^>]*?)\ssrcset\s*=\s*(["']).*?\2"#, with: "$1", options: .regularExpression)
    }

    // MARK: Inhalt

    static func render(_ content: String, ext: String, title: String) async throws -> Data {
        switch ext {
        case "pdf": return try await PagePrinter().pdf(page(content, title: title))
        case "png", "jpg", "jpeg": return try await PagePrinter().picture(page(content, title: title, picture: true), png: ext == "png")
        case "docx": return OfficeWriter.docx(Markup.parse(isHTML(content) ? FileReader.stripped(content) : content))
        case "xlsx":
            let s = OfficeWriter.sheets(content)
            guard !s.isEmpty else { throw Problem("Keine Tabelle gefunden. Schreib content als Markdown-Tabelle oder CSV.") }
            return OfficeWriter.xlsx(s)
        case "pptx":
            let s = OfficeWriter.slides(content)
            guard !s.isEmpty else { throw Problem("Keine Folien gefunden. Beginne jede Folie mit einer #-Überschrift.") }
            return OfficeWriter.pptx(s)
        case "rtf":
            // Formeln als Text, denn RTF kennt kein MathML
            let html = Markup.html(Markup.parse(content).map(plainMath))
            guard let a = NSAttributedString(html: Data("<meta charset=utf-8><body style=\"font-family:Helvetica;font-size:12pt\">\(html)".utf8), documentAttributes: nil),
                  let d = a.rtf(from: NSRange(location: 0, length: a.length)) else { throw Problem("Die RTF-Datei ließ sich nicht erzeugen.") }
            return d
        case "html", "htm": return Data((isHTML(content) ? content : page(content, title: title)).utf8)
        case "csv":
            // Tabelle in Markdown → CSV, das auch deutsches Excel richtig öffnet
            let isTable = Markup.parse(content).contains { if case .table = $0.kind { return true }; return false }
            guard isTable, let t = OfficeWriter.sheets(content).first else { return Data(content.utf8) }
            let rows = t.rows.map { $0.map { $0.contains { ";\"\n".contains($0) } ? "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" : $0 }.joined(separator: ";") }
            return Data(("\u{FEFF}" + rows.joined(separator: "\r\n") + "\r\n").utf8)
        default:
            guard !binary.contains(ext) else {
                throw Problem("„.\(ext)“ kann OSKAR nicht direkt schreiben. Nimm docx statt doc/pages/odt, xlsx statt xls/numbers, pptx statt ppt/key, png statt anderer Bilder – oder sag ehrlich, dass es nicht geht.")
            }
            return Data(content.utf8)
        }
    }

    private static func plainMath(_ b: Markup.Block) -> Markup.Block {
        func f(_ s: [Markup.Span]) -> [Markup.Span] { s.map { var x = $0; x.text = $0.plain; x.math = false; return x } }
        var b = b
        switch b.kind {
        case .heading(let n, let s): b.kind = .heading(n, f(s))
        case .paragraph(let s): b.kind = .paragraph(f(s))
        // Einzüge von Listen gehen beim Umwandeln verloren → Zeichen vor den Text
        case .bullet(let s): b.kind = .paragraph([.init(text: "• ")] + f(s))
        case .numbered(let n, let s): b.kind = .paragraph([.init(text: "\(n). ")] + f(s))
        case .quote(let s): b.kind = .quote(f(s))
        case .table(let r, let a): b.kind = .table(r.map { $0.map(f) }, a)
        case .math(let m): b.kind = .paragraph([.init(text: MathNode.parse(m).plain)])
        default: break
        }
        return b
    }

    static func isHTML(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(<!doctype html|<(html|head|body|style|div|section|main|article|header|table|svg)\b)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func page(_ content: String, title: String, picture: Bool = false) -> String {
        // Nichts nachladen, nichts ausführen: Der Inhalt kann aus gelesenen Webseiten stammen
        let guardTag = "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'\">"
            // Ohne das lässt der Druck Hintergrundflächen weg und macht weiße Schrift grau
            + "<style>*,*::before,*::after{-webkit-print-color-adjust:exact!important;print-color-adjust:exact!important}</style>"
        if isHTML(content) { return "<!doctype html>\(guardTag)<title>\(title.xml)</title>" + content.replacingOccurrences(of: #"(?i)<!doctype html>"#, with: "", options: .regularExpression) }
        return """
        <!doctype html><html lang="de"><head>\(guardTag)<title>\(title.xml)</title><style>
        body{font:11pt/1.5 -apple-system,"Helvetica Neue",Arial,sans-serif;color:#1a1c20;margin:0\(picture ? ";padding:36px" : "")}
        h1{font-size:20pt;line-height:1.2;margin:0 0 .6em}h2{font-size:14.5pt;margin:1.5em 0 .5em}h3{font-size:12pt;margin:1.2em 0 .4em}h4,h5,h6{font-size:11pt;margin:1em 0 .3em}
        h1,h2,h3,h4{break-after:avoid}p{margin:.55em 0;orphans:2;widows:2}
        .li{display:flex;margin:.3em 0}.li>span{flex:0 0 1.7em}.li>div{flex:1;min-width:0}
        .math{margin:.8em 0;break-inside:avoid}math{font-family:"STIX Two Math",math;font-size:1.08em}
        table{border-collapse:collapse;margin:1em 0;max-width:100%;break-inside:auto}tr{break-inside:avoid}th,td{border:1px solid #c5cad3;padding:.35em .65em;vertical-align:top}th{background:#f0f2f5}
        pre{background:#f5f5f7;border-radius:5px;padding:.8em 1em;font:9pt/1.45 Menlo,monospace;white-space:pre-wrap;overflow-wrap:anywhere}code{font:.88em Menlo,monospace;background:#f2f2f4;border-radius:3px;padding:.05em .25em}
        blockquote{margin:.8em 0;padding:.1em 0 .1em 1em;border-left:3px solid #c5cad3;color:#50545c}
        figure{margin:1em 0;text-align:center;break-inside:avoid}figure img,figure svg{max-width:100%;max-height:22cm}figcaption{font-size:9.5pt;color:#555}
        hr{border:0;border-top:1px solid #c5cad3;margin:1.4em 0}a{color:#0b57c2}*{-webkit-print-color-adjust:exact}
        </style></head><body>\(Markup.html(Markup.parse(content)))</body></html>
        """
    }
}

/// Setzt eine Seite unsichtbar mit WebKit und gibt sie als PDF (A4, mit Seitenzahlen) oder Bild aus.
@MainActor
private final class PagePrinter: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private let window: NSWindow
    private var loaded: CheckedContinuation<Void, Error>?
    private var printed: CheckedContinuation<Bool, Never>?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let frame = CGRect(x: 0, y: 0, width: 820, height: 1160)
        web = WKWebView(frame: frame, configuration: cfg)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = web
        super.init()
        web.navigationDelegate = self
        web.appearance = NSAppearance(named: .aqua)
    }

    private func load(_ html: String) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in loaded = c; web.loadHTMLString(html, baseURL: nil) }
        try await Task.sleep(for: .milliseconds(150)) // Schriften und Bilder fertig setzen
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded?.resume(); loaded = nil }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loaded?.resume(throwing: e); loaded = nil }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loaded?.resume(throwing: e); loaded = nil }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { loaded?.resume(throwing: FileMaker.Problem("Die Seite ließ sich nicht setzen.")); loaded = nil }
    /// Nur die eigene Seite laden (kein <meta refresh> o. Ä. nach draußen).
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(a.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    private static let fitText = #"""
    (() => { const W = document.documentElement.clientWidth, r = document.createRange();
      for (const e of document.body.querySelectorAll('*')) {
        if (e.closest('svg') || ![...e.childNodes].some(n => n.nodeType === 3 && n.data.trim())) continue;
        r.selectNodeContents(e); let b = r.getBoundingClientRect();
        if (!b.width || b.left >= W || b.right <= W + 1) continue; // nur, was wirklich übersteht
        const edge = W - Math.max(0, Math.min(b.left, 80)); // rechts so viel Luft wie links
        for (let i = 0; i < 30 && b.right > edge + 1; i++) { e.style.setProperty('font-size', parseFloat(getComputedStyle(e).fontSize) * 0.95 + 'px', 'important'); b = r.getBoundingClientRect(); } }
      // Der Druck setzt von sich aus nur 744 px breit und damit 7 % zu groß. Ein Blatt von festen 794 px (210 mm) stimmt und schneidet selbst am Rand ab.
      const h = document.documentElement, from = getComputedStyle(document.body), own = getComputedStyle(h);
      if (own.backgroundImage === 'none' && /^(transparent|rgba\(0, 0, 0, 0\))$/.test(own.backgroundColor))
        for (const k of ['Color', 'Image', 'Size', 'Position', 'Repeat']) h.style['background' + k] = from['background' + k];
      for (const [k, v] of Object.entries({ width: '794px', 'min-height': '1122px', 'box-sizing': 'border-box', margin: '0', overflow: 'visible', contain: 'paint' })) h.style.setProperty(k, v, 'important');
      const b = document.body.style; // Schmuck, der über den Rand ragt, abschneiden statt das Blatt zu verkleinern
      const below = [...document.body.querySelectorAll('*')].some(e => {
        if (!/^(img|svg|table)$/i.test(e.tagName) && ![...e.childNodes].some(n => n.nodeType === 3 && n.data.trim())) return false;
        r.selectNode(e); return r.getBoundingClientRect().bottom > 1123; });
      const tail = !below && h.scrollHeight > 1123; // unten nur Schmuck: keine zweite Seite dafür
      if (h.scrollWidth > W || tail) { if (from.position === 'static') b.position = 'relative'; b.boxSizing = 'border-box'; const tall = 1122 - Math.max(0, document.body.getBoundingClientRect().top) + 'px'; b.minHeight = tall; b.setProperty('overflow-x', 'clip', 'important');
        if (tail) { b.setProperty('height', tall, 'important'); b.setProperty('overflow-y', 'clip', 'important'); } }
      return true; })()
    """#

    func pdf(_ html: String) async throws -> Data {
        // Plakate und Flyer mit @page { margin: 0 } gehen bis an den Rand, 1 CSS-Millimeter ist dann 1 Millimeter auf dem Papier
        let bleed = html.range(of: #"@page\s*\{[^}]*margin\s*:\s*0(mm|cm|px|pt|in)?\s*[;}]"#, options: [.regularExpression, .caseInsensitive]) != nil
        if bleed { web.frame = CGRect(x: 0, y: 0, width: 794, height: 1123); window.setContentSize(web.frame.size) }
        try await load(html)
        // Ragt ein zu langes Wort über den Rand, verkleinert der Druck sonst das ganze Blatt und lässt weiße Streifen stehen
        if bleed { _ = try? await web.evaluateJavaScript(Self.fitText) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: url])
        info.paperSize = NSSize(width: 595.28, height: 841.89)
        info.topMargin = 54; info.bottomMargin = 58; info.leftMargin = 56; info.rightMargin = 56
        if bleed { info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0 }
        info.horizontalPagination = .fit; info.verticalPagination = .automatic
        info.isHorizontallyCentered = false; info.isVerticallyCentered = false
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false; op.showsProgressPanel = false
        op.view?.frame = web.bounds
        // WebKit druckt nur über ein Fenster zuverlässig, `run()` liefert leere Seiten
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            printed = c
            op.runModal(for: window, delegate: self, didRun: #selector(done(_:success:context:)), contextInfo: nil)
        }
        guard ok, let doc = PDFDocument(url: url), doc.pageCount > 0 else { throw FileMaker.Problem("Das PDF ließ sich nicht erzeugen.") }
        return numbered(doc) ?? doc.dataRepresentation() ?? Data()
    }
    @objc private func done(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) { printed?.resume(returning: success); printed = nil }

    /// „2 / 5“ unten in die Mitte, ab zwei Seiten.
    private func numbered(_ doc: PDFDocument) -> Data? {
        guard doc.pageCount > 1 else { return nil }
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else { return nil }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let ref = page.pageRef else { return nil }
            var box = page.bounds(for: .mediaBox)
            ctx.beginPage(mediaBox: &box)
            ctx.drawPDFPage(ref)
            let s = NSAttributedString(string: "\(i + 1) / \(doc.pageCount)", attributes: [.font: NSFont.systemFont(ofSize: 8.5), .foregroundColor: NSColor(white: 0.45, alpha: 1)])
            let l = CTLineCreateWithAttributedString(s)
            ctx.textPosition = CGPoint(x: box.midX - CTLineGetTypographicBounds(l, nil, nil, nil) / 2, y: 28)
            CTLineDraw(l, ctx)
            ctx.endPage()
        }
        ctx.closePDF()
        return out as Data
    }

    func picture(_ html: String, png: Bool) async throws -> Data {
        try await load(html)
        // Skripte der Seite sind aus, eigene Abfragen gehen trotzdem
        let size = try? await web.evaluateJavaScript("(() => { const s = document.body.children.length === 1 && document.body.firstElementChild.tagName.toLowerCase() === 'svg' ? document.body.firstElementChild.getBoundingClientRect() : null; return [s ? s.right : document.documentElement.scrollWidth, s ? s.bottom : document.body.getBoundingClientRect().bottom]; })()") as? [NSNumber]
        let w = min(max(size?.first?.doubleValue ?? 820, 50), 4000), h = min(max(size?.last?.doubleValue ?? 1160, 50), 8000)
        web.frame = CGRect(x: 0, y: 0, width: w, height: h)
        window.setContentSize(web.frame.size)
        try await Task.sleep(for: .milliseconds(200))
        let cfg = WKSnapshotConfiguration()
        cfg.rect = web.bounds
        cfg.snapshotWidth = NSNumber(value: w * 2 / Double(window.backingScaleFactor))
        cfg.afterScreenUpdates = true
        let img = try await web.takeSnapshot(configuration: cfg)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let d = NSBitmapImageRep(cgImage: cg).representation(using: png ? .png : .jpeg, properties: [.compressionFactor: 0.92]) else { throw FileMaker.Problem("Das Bild ließ sich nicht erzeugen.") }
        return d
    }
}
#endif
