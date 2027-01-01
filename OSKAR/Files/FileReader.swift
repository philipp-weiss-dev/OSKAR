import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import QuickLookThumbnailing
import Speech
import UniformTypeIdentifiers
import Vision
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Macht aus (fast) jeder Datei Text fürs Modell: PDF (auch gescannt), Office, OpenDocument, EPUB, Bilder, Ton und Video,
/// Archive, alles Textartige. Alles läuft auf dem Gerät. Was OSKAR nicht kennt, liest er über die Vorschau des Systems.
enum FileReader {
    struct Content: Sendable {
        var kind: String
        var text: String
        /// Hinweis fürs Modell, z. B. dass nur die erste Seite lesbar war.
        var note = ""
    }
    struct Unreadable: LocalizedError { let errorDescription: String? }
    /// So viele Zeichen gehen auf einmal ans Modell; mehr über `part`.
    static let partLength = 30_000
    static let maxBytes = 300_000_000

    // MARK: Einstieg

    static func read(_ url: URL, mime: String? = nil) async throws -> Content {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var isDir: ObjCBool = false
        // Pakete (.rtfd, manche .pages) sind Ordner
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            if url.pathExtension.lowercased() == "rtfd", let t = await rich(url) { return Content(kind: "Textdokument", text: t) }
            return try await preview(url)
        }
        let ext = realExtension(url, mime: mime)
        if let t = UTType(filenameExtension: ext), t.conforms(to: .audiovisualContent) { return try await transcript(url) }
        guard size <= maxBytes else { throw Unreadable(errorDescription: "Die Datei ist zu groß zum Lesen (\(size / 1_000_000) MB).") }
        guard size > 0 else { throw Unreadable(errorDescription: "Die Datei ist leer (0 Byte).") }
        let work = Task.detached(priority: .userInitiated) { try direct(url, ext: ext) }
        let found = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        if let found { return found }
        if ["doc", "docx", "odt", "rtf", "wordml", "webarchive", "html", "htm", "xhtml"].contains(ext), let t = await rich(url) {
            return Content(kind: "Textdokument", text: t)
        }
        return try await preview(url)
    }

    /// Teil `part` (ab 1) eines langen Textes, mit Hinweis, wie es weitergeht.
    static func slice(_ text: String, part: Int, length: Int = partLength) -> String {
        guard text.count > length else { return text }
        let total = (text.count + length - 1) / length, p = min(max(part, 1), total)
        let piece = text.dropFirst((p - 1) * length).prefix(length)
        return "[Teil \(p) von \(total)]\n\(piece)" + (p < total ? "\n[… weiter mit part: \(p + 1)]" : "")
    }

    // MARK: Erkennen

    /// Endungen lügen, und Downloads haben oft gar keine: erst der Inhalt, dann MIME-Typ, dann Endung.
    private static func realExtension(_ url: URL, mime: String?) -> String {
        let ext = url.pathExtension.lowercased()
        let head = (try? FileHandle(forReadingFrom: url)).flatMap { h -> Data? in defer { try? h.close() }; return try? h.read(upToCount: 1024) } ?? Data()
        if head.range(of: Data("%PDF-".utf8)) != nil { return "pdf" }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if head.starts(with: Data("{\\rtf".utf8)) { return "rtf" }
        if !ext.isEmpty, UTType(filenameExtension: ext)?.isDynamic == false { return ext }
        if let mime, let t = UTType(mimeType: mime), t != .data, let e = t.preferredFilenameExtension { return e }
        return head.starts(with: [0x50, 0x4B, 3, 4]) ? "zip" : ext
    }

    private static func direct(_ url: URL, ext: String) throws -> Content? {
        if ext == "pdf" { return try pdf(url) }
        if let t = UTType(filenameExtension: ext), t.conforms(to: .image), !t.conforms(to: .svg) { return try image(url) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.prefix(4).elementsEqual([0x50, 0x4B, 3, 4]), let zip = ZipReader(data) { return archive(zip) }
        if ["rtf", "webarchive", "html", "htm", "xhtml", "doc"].contains(ext) { return nil } // → formatierter Text
        guard data.count <= 30_000_000 else { throw Unreadable(errorDescription: "Die Datei ist zu groß zum Lesen (\(data.count / 1_000_000) MB).") }
        return plain(data).map { Content(kind: "Text", text: $0) }
    }

    private static func plain(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        guard !data.prefix(8000).contains(0) else { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        guard let s = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        // Binäres sieht als Latin-1 „lesbar“ aus: zu viele Steuerzeichen → doch kein Text
        let odd = s.unicodeScalars.prefix(4000).filter { $0.value < 32 && ![9, 10, 12, 13].contains($0.value) }.count
        return odd < 20 ? s : nil
    }

    // MARK: PDF

    private static func pdf(_ url: URL) throws -> Content {
        guard let doc = PDFDocument(url: url) else { throw Unreadable(errorDescription: "Das PDF ist beschädigt und lässt sich nicht öffnen.") }
        guard !doc.isLocked else { throw Unreadable(errorDescription: "Das PDF ist mit einem Passwort geschützt. Bitte den Nutzer, es zu entsperren.") }
        var out: [String] = [], scanned = 0, skipped = 0
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: i) else { continue }
            var text = umlauts(formulaText(page) ?? page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // Kaum Text oder unlesbare Schriftkodierung → Seite als Bild lesen
            let letters = text.filter { $0.isLetter || $0.isNumber }.count
            if letters < 25 || Double(letters) < Double(text.count) * 0.25 {
                if scanned < 60 {
                    scanned += 1
                    let seen = autoreleasepool { render(page).map(recognize) ?? "" }
                    if seen.count > text.count || letters < 25 && !seen.isEmpty { text = seen }
                } else { skipped += 1 }
            }
            out.append("— Seite \(i + 1) von \(doc.pageCount) —\n" + (text.isEmpty ? "(kein Text erkennbar, vielleicht nur ein Bild)" : text))
        }
        var note = scanned > 0 ? "\(scanned) Seite(n) per Texterkennung gelesen; Formeln und Handschrift können Fehler enthalten." : ""
        if skipped > 0 { note += " \(skipped) weitere gescannte Seiten wurden ausgelassen." }
        // In PDFs stehen Formeln als lose Zeichen: Hochzahlen, Brüche und Summengrenzen rutschen auf eigene Zeilen
        if out.contains(where: { $0.contains { formulaSigns.contains($0) } }) {
            note += " Formeln stehen zerrissen im Text. Zeichen in ‹…› sind klein gesetzt, also Hochzahl oder Index: 3‹xz› heißt 3 hoch xz, nie 3·x·z. "
                + "Bruchstriche und Summenzeichen fehlen, Zähler und Nenner stehen auf eigenen Zeilen. Ein − im Text ist immer ein echtes Minus, nie ein Bruchstrich. "
                + "Setz sie sinngemäß zusammen; ist eine nicht eindeutig, nenne in deinem Ergebnis ausdrücklich, welche Lesart du angenommen hast."
        }
        return Content(kind: "PDF, \(doc.pageCount) Seite(n)", text: out.joined(separator: "\n\n"), note: note.trimmingCharacters(in: .whitespaces))
    }

    private static let formulaSigns = "∑∫√∈≤≥∞∂ℝℕ∀∃→ℓ"

    /// Auf Seiten mit Formeln: klein gesetzte Zeichen (Hochzahlen, Indizes) in ‹…›, sonst würde aus 3 hoch xz ein 3xz.
    /// Ob hoch oder tief, verrät PDFKit nicht zuverlässig.
    private static func formulaText(_ page: PDFPage) -> String? {
        guard let a = page.attributedString, a.string.contains(where: { formulaSigns.contains($0) }) else { return nil }
        let s = a.string as NSString
        var sizes = [CGFloat](repeating: 0, count: s.length), count: [Int: Int] = [:]
        a.enumerateAttribute(.font, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            #if os(macOS)
            let size = (v as? NSFont)?.pointSize ?? 0
            #else
            let size = (v as? UIFont)?.pointSize ?? 0
            #endif
            for i in r.location..<r.location + r.length { sizes[i] = size }
            count[Int(size * 10), default: 0] += r.length
        }
        let small = CGFloat(count.max { $0.value < $1.value }?.key ?? 0) / 10 * 0.85
        guard small > 0 else { return nil }
        let out = NSMutableString()
        var i = 0, plain = 0
        while i < s.length {
            if i > 0, sizes[i] < small, sizes[i - 1] >= small, s.character(at: i - 1) > 32 {
                var j = i
                while j < s.length, sizes[j] < small, s.character(at: j) != 10 { j += 1 }
                let run = s.substring(with: NSRange(location: i, length: j - i)), t = run.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t.count <= 24 {
                    out.append(s.substring(with: NSRange(location: plain, length: i - plain)) + "‹\(t)›" + (run.hasSuffix(" ") ? " " : ""))
                    plain = j
                }
                i = j
            } else { i += 1 }
        }
        out.append(s.substring(from: plain))
        return out as String
    }

    /// LaTeX-PDFs mit alten Schriften liefern „f ¨ur“ statt „für“.
    static func umlauts(_ s: String) -> String {
        guard s.contains("¨") else { return s }
        var t = s
        for (a, b) in ["a": "ä", "o": "ö", "u": "ü", "A": "Ä", "O": "Ö", "U": "Ü"] {
            t = t.replacingOccurrences(of: #"(?<=\p{L}) ?¨\s?"# + a, with: b, options: .regularExpression).replacingOccurrences(of: "¨" + a, with: b).replacingOccurrences(of: "¨ " + a, with: b)
        }
        return t
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let turned = page.rotation % 180 != 0
        let w = turned ? box.height : box.width, h = turned ? box.width : box.height
        let scale = min(2.6, 3500 / max(w, h))
        guard let ctx = CGContext(data: nil, width: max(1, Int(w * scale)), height: max(1, Int(h * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    // MARK: Bilder

    static func recognize(_ image: CGImage) -> String {
        // Die schnelle Hardware ist manchmal belegt oder ihr Zwischenspeicher voll – dann rechnet der Prozessor, statt „kein Text“ zu melden
        for cpu in [false, true] {
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .accurate
            r.recognitionLanguages = ["de-DE", "en-US"]
            r.usesLanguageCorrection = true
            if cpu { r.usesCPUOnly = true }
            do {
                try VNImageRequestHandler(cgImage: image).perform([r])
                let text = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                if !text.isEmpty || cpu { return text }
                print("[OSKAR.Datei] Texterkennung (Standard) fand nichts")
            } catch { print("[OSKAR.Datei] Texterkennung (\(cpu ? "Prozessor" : "Standard")): \(error)") }
        }
        return ""
    }

    private static func image(_ url: URL) throws -> Content {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 4000] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateThumbnailAtIndex(src, 0, options) else {
            throw Unreadable(errorDescription: "Das Bild lässt sich nicht öffnen.")
        }
        let text = recognize(img)
        let c = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: img).perform([c])
        let labels = (c.results ?? []).filter { $0.confidence > 0.35 }.prefix(8).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        return Content(kind: "Bild", text: (text.isEmpty ? "Kein Text im Bild." : "Text im Bild:\n\(text)")
                       + (labels.isEmpty ? "" : "\nZu sehen ist vermutlich (grobe Einordnung): " + labels.joined(separator: ", ")),
                       note: "Vom Bild kennst du nur diese Angaben; beschreibe nichts darüber hinaus.")
    }

    /// Unbekanntes Format: das Vorschaubild des Systems lesen (Pages, Numbers, Keynote, altes Excel …).
    private static func preview(_ url: URL) async throws -> Content {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1400, height: 1800), scale: 2, representationTypes: .thumbnail)
        let shot = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req)
        if let img = shot?.cgImage {
            let text = await Task.detached { recognize(img) }.value
            if !text.isEmpty {
                return Content(kind: "Vorschau", text: text, note: "Dieses Format kann OSKAR nicht vollständig öffnen; das ist nur die erste Seite aus der Vorschau. "
                               + "Fürs Ganze die Datei in ihrer App als PDF exportieren.")
            }
        }
        throw Unreadable(errorDescription: "Das Format „.\(url.pathExtension)“ enthält keinen Text, den OSKAR lesen kann.")
    }

    // MARK: Formatierter Text

    @MainActor private static func rich(_ url: URL) -> String? {
        // HTML ohne Netz und Skripte: Tags selbst entfernen, statt es laden zu lassen
        if ["html", "htm", "xhtml"].contains(url.pathExtension.lowercased()) || url.pathExtension.isEmpty,
           let d = try? Data(contentsOf: url), let s = plain(d) { return stripped(s) }
        guard let a = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else { return nil }
        let t = a.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func stripped(_ html: String) -> String {
        var s = html
        for (p, r) in [(#"(?is)<(script|style|head)\b.*?</\1>"#, ""), (#"(?s)<!--.*?-->"#, ""), (#"\s+"#, " "),
                       (#"(?i)<br\s*/?>|</(p|div|li|tr|h[1-6]|section|article|blockquote)>"#, "\n"), (#"(?i)</t[dh]>"#, "\t"), (#"<[^>]+>"#, "")] {
            s = s.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return entities(s).replacingOccurrences(of: #"[ ]*\n\s*"#, with: "\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (a, b) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&auml;": "ä", "&ouml;": "ö", "&uuml;": "ü",
                       "&Auml;": "Ä", "&Ouml;": "Ö", "&Uuml;": "Ü", "&szlig;": "ß", "&euro;": "€", "&ndash;": "–", "&mdash;": "—", "&hellip;": "…"] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        if let re = try? NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]{1,6});"#) {
            for m in re.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
                guard let r = Range(m.range, in: t), let x = Range(m.range(at: 1), in: t), let n = Range(m.range(at: 2), in: t),
                      let v = UInt32(t[n], radix: t[x].isEmpty ? 10 : 16), let u = Unicode.Scalar(v) else { continue }
                t.replaceSubrange(r, with: String(Character(u)))
            }
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: Office, OpenDocument, EPUB, ZIP

    private static func archive(_ zip: ZipReader) -> Content? {
        let names = zip.entries.map(\.name)
        func numbered(_ prefix: String) -> [String] {
            names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".xml") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        if names.contains("word/document.xml") {
            let parts = ["word/document.xml", "word/footnotes.xml", "word/endnotes.xml", "word/comments.xml"]
            let texts = parts.compactMap { n in zip.read(n).map { XMLText.read($0, breaks: ["p", "tr"], cells: ["tc"]) } }.filter { !$0.isEmpty }
            return Content(kind: "Word-Dokument", text: texts.joined(separator: "\n\n"))
        }
        if names.contains("xl/workbook.xml") { return Content(kind: "Excel-Tabelle", text: Sheets.read(zip)) }
        if names.contains("ppt/presentation.xml") {
            let slides = numbered("ppt/slides/slide")
            let text = slides.enumerated().map { i, n -> String in
                let body = zip.read(n).map { XMLText.read($0, breaks: ["p", "tr"], cells: ["tc"]) } ?? ""
                let notes = zip.read(n.replacingOccurrences(of: "slides/slide", with: "notesSlides/notesSlide")).map { XMLText.read($0, breaks: ["p"], cells: []) } ?? ""
                return "— Folie \(i + 1) —\n\(body)" + (notes.isEmpty ? "" : "\nNotizen: \(notes)")
            }
            return Content(kind: "PowerPoint, \(slides.count) Folie(n)", text: text.joined(separator: "\n\n"))
        }
        if names.contains("mimetype"), let c = zip.read("content.xml") { // OpenDocument
            return Content(kind: "OpenDocument", text: XMLText.read(c, breaks: ["p", "h", "table-row"], cells: ["table-cell"]))
        }
        if names.contains("META-INF/container.xml") { // EPUB: Reihenfolge aus dem Inhaltsverzeichnis
            let pages = epubOrder(zip) ?? names.filter { $0.hasSuffix("html") || $0.hasSuffix("htm") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let text = pages.compactMap { zip.read($0).flatMap(plain).map(stripped) }.filter { !$0.isEmpty }
            return Content(kind: "E-Book", text: text.joined(separator: "\n\n"))
        }
        if names.contains(where: { $0.hasPrefix("Index/") || $0 == "Index.zip" }) { return nil } // Pages & Co. → Vorschau
        // Gewöhnliches Archiv: Verzeichnis und was darin Text ist
        let files = zip.entries.filter { !$0.name.hasSuffix("/") && !$0.name.hasPrefix("__MACOSX") }
        var text = "Inhalt des Archivs (\(files.count) Dateien):\n" + files.prefix(300).map { "- \($0.name) · \($0.size) Byte" }.joined(separator: "\n")
        for e in files where e.size < 200_000 && text.count < 400_000 {
            let t = UTType(filenameExtension: (e.name as NSString).pathExtension)
            guard t == nil || t!.conforms(to: .text), let d = zip.read(e), let s = plain(d), !s.isEmpty else { continue }
            text += "\n\n— \(e.name) —\n\(s)"
        }
        return Content(kind: "Archiv", text: text, note: "PDFs und andere Dokumente im Archiv sind nur aufgelistet.")
    }

    private static func epubOrder(_ zip: ZipReader) -> [String]? {
        guard let opf = zip.entries.first(where: { $0.name.hasSuffix(".opf") }), let d = zip.read(opf) else { return nil }
        let items = XMLText.elements(d, ["item", "itemref"])
        var href: [String: String] = [:]
        for i in items { if let id = i["id"], let h = i["href"] { href[id] = h } }
        let dir = (opf.name as NSString).deletingLastPathComponent
        let pages = items.compactMap { $0["idref"].flatMap { href[$0] } }.map { h -> String in
            let p = h.removingPercentEncoding ?? h
            return dir.isEmpty ? p : (dir as NSString).appendingPathComponent(p)
        }
        return pages.isEmpty ? nil : pages
    }

    // MARK: Ton und Video

    /// Schreibt mit, was gesprochen wird – auf dem Gerät, nie über Apples Server.
    private static func transcript(_ url: URL) async throws -> Content {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else {
            throw Unreadable(errorDescription: "Die Datei hat keine Tonspur, aus der OSKAR etwas mitschreiben könnte.")
        }
        guard seconds < 3 * 3600 else { throw Unreadable(errorDescription: "Die Aufnahme ist länger als drei Stunden – das ist zu viel auf einmal.") }
        // Video: erst den Ton herausziehen
        var audio = url
        if (try? AVAudioFile(forReading: url)) == nil {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-ton-\(UUID().uuidString).m4a")
            guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw Unreadable(errorDescription: "Die Tonspur lässt sich nicht lesen.") }
            ex.outputURL = out; ex.outputFileType = .m4a
            await ex.export()
            guard ex.status == .completed else { throw Unreadable(errorDescription: "Die Tonspur lässt sich nicht lesen.") }
            audio = out
        }
        defer { if audio != url { try? FileManager.default.removeItem(at: audio) } }
        let text: String
        if #available(macOS 26.0, iOS 26.0, *), let t = try await analyzed(audio) { text = t } else { text = try await recognized(audio) }
        guard !text.isEmpty else { throw Unreadable(errorDescription: "In der Aufnahme ist keine Sprache zu erkennen (z. B. nur Musik).") }
        return Content(kind: "Aufnahme, \(Int(seconds / 60)):\(String(format: "%02d", Int(seconds) % 60)) min", text: text, note: "Automatische Mitschrift, einzelne Wörter können falsch sein.")
    }

    @available(macOS 26.0, iOS 26.0, *)
    private static func analyzed(_ url: URL) async throws -> String? {
        let want = Locale(identifier: Prefs.language)
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: want) else { return nil }
        let t = SpeechTranscriber(locale: locale, preset: .transcription)
        guard await AssetInventory.status(forModules: [t]) == .installed else { return nil }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [t]), source = try AudioChunks(url, format: format)
        let collect = Task { () -> String in
            var s = ""
            for try await r in t.results where r.isFinal { s += String(r.text.characters) }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Nie endlos warten, falls der Erkenner stehen bleibt
        let limit = max(60, source.seconds)
        let clock = Task { try await Task.sleep(for: .seconds(limit)); collect.cancel(); await analyzer.cancelAndFinishNow() }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler {
            try await analyzer.start(inputSequence: AsyncStream(unfolding: { source.next().map { AnalyzerInput(buffer: $0) } }))
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await collect.value
        } onCancel: { collect.cancel(); Task { await analyzer.cancelAndFinishNow() } }
    }

    /// Liest eine Tondatei stückweise im Format des Erkenners, damit lange Aufnahmen nicht ganz im Speicher liegen.
    private final class AudioChunks: @unchecked Sendable {
        private let file: AVAudioFile, converter: AVAudioConverter, format: AVAudioFormat
        private var done = false
        var seconds: Double { Double(file.length) / file.processingFormat.sampleRate }
        init(_ url: URL, format: AVAudioFormat) throws {
            file = try AVAudioFile(forReading: url)
            self.format = format
            guard let c = AVAudioConverter(from: file.processingFormat, to: format) else { throw Unreadable(errorDescription: "Dieses Tonformat lässt sich nicht umwandeln.") }
            converter = c
        }
        func next() -> AVAudioPCMBuffer? {
            guard !done, !Task.isCancelled, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000) else { return nil }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { [file] n, state in
                guard file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n),
                      (try? file.read(into: b, frameCount: n)) != nil, b.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                state.pointee = .haveData
                return b
            }
            if status != .haveData { done = true }
            return out.frameLength > 0 ? out : nil
        }
    }

    private static func recognized(_ url: URL) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw Unreadable(errorDescription: "Zum Mitschreiben fehlt die Erlaubnis für Spracherkennung (Systemeinstellungen → Datenschutz).")
        }
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: Prefs.language)), r.supportsOnDeviceRecognition else {
            throw Unreadable(errorDescription: "Für diese Sprache ist keine Spracherkennung auf dem Gerät installiert.")
        }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = false
        final class Box: @unchecked Sendable { var task: SFSpeechRecognitionTask?; var done = false }
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
                box.task = r.recognitionTask(with: req) { result, error in
                    guard !box.done else { return }
                    if let result, result.isFinal { box.done = true; c.resume(returning: result.bestTranscription.formattedString) }
                    else if let error { box.done = true; c.resume(throwing: error) }
                }
            }
        } onCancel: { box.task?.cancel() }
    }
}

// MARK: - XML

/// Liest nur den Text aus Office-XML. Namensräume werden ignoriert, externe Verweise nie geladen.
final class XMLText: NSObject, XMLParserDelegate {
    private var out = "", breaks: Set<String> = [], cells: Set<String> = [], wanted: Set<String> = [], found: [[String: String]] = []
    private var skip = 0, inText = 0
    /// Word und PowerPoint schreiben Text nur in <t>; OpenDocument direkt in die Absätze.
    private var onlyT = true
    /// Klammern um Word-Formeln: Zeichen und ob die öffnende schon geschrieben ist
    private var fences: [(open: String, close: String, written: Bool)] = []
    private var nary: String?
    private var matrix = 0

    static func read(_ data: Data, breaks: Set<String>, cells: Set<String>) -> String {
        let x = XMLText(); x.breaks = breaks; x.cells = cells; x.onlyT = !breaks.contains("table-row")
        x.parse(data)
        return x.out.replacingOccurrences(of: #"[\t ]*\n(\s*\n)+"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n\t"#, with: "\t", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func elements(_ data: Data, _ names: Set<String>) -> [[String: String]] {
        let x = XMLText(); x.wanted = names
        x.parse(data)
        return x.found
    }
    private func parse(_ d: Data) {
        let p = XMLParser(data: d)
        p.shouldResolveExternalEntities = false
        p.delegate = self
        p.parse()
    }
    static func local(_ n: String) -> String { n.split(separator: ":").last.map(String.init) ?? n }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let n = Self.local(e)
        if wanted.contains(n) { found.append(a) }
        switch n {
        case "t": inText += 1
        case "tab": if onlyT, a.isEmpty { out += "\t" } else if !onlyT { out += "\t" }
        case "br", "line-break": out += "\n"
        case "s" where !onlyT: out += " "
        case "delText", "instrText", "tracked-changes": skip += 1
        // Brüche und Hochzahlen aus Word-Formeln lesbar halten
        case "num", "den": out += "("
        case "sup" where onlyT: out += "^("
        case "sub" where onlyT: out += "_("
        case "rad": out += "√("
        case "d" where onlyT: fences.append(("(", ")", false))
        case "begChr": if let v = a["m:val"], !fences.isEmpty { fences[fences.count - 1].open = v }
        case "endChr": if let v = a["m:val"], !fences.isEmpty { fences[fences.count - 1].close = v }
        case "e" where onlyT: if let f = fences.last, !f.written { out += f.open; fences[fences.count - 1].written = true }
        case "m" where onlyT: matrix += 1
        case "nary": nary = "∫"
        case "chr": if nary != nil, let v = a["m:val"] { nary = v }
        default: break
        }
    }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        let n = Self.local(e)
        switch n {
        case "t": inText -= 1
        case "delText", "instrText", "tracked-changes": skip -= 1
        case "num": out += ")/"
        case "den", "rad": out += ")"
        case "sup" where onlyT, "sub" where onlyT: out += ")"
        case "d" where onlyT: if let f = fences.popLast() { out += f.close }
        case "naryPr": out += nary ?? ""; nary = nil
        case "lim" where onlyT: out += " "
        case "e" where onlyT && matrix > 0: out += " "
        case "mr": out += "; "
        case "m" where onlyT: matrix -= 1
        default: break
        }
        if breaks.contains(n) { out += "\n" } else if cells.contains(n) { out += "\t" }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) {
        if skip == 0, !onlyT || inText > 0 { out += s }
    }
}

/// Excel: je Blatt Zeile für Zeile, Zellen mit Tab getrennt.
private final class Sheets: NSObject, XMLParserDelegate {
    private var shared: [String] = [], rows: [String] = [], row: [Int: String] = [:]
    private var inFormula = false, formula = ""
    private var text = "", type = "", col = 0, collecting = false, isShared = false, phonetic = false
    /// Zellformate, die ein Datum oder eine Uhrzeit bedeuten – Excel speichert dafür nur Zahlen.
    private var dateStyles: Set<Int> = [], style = 0, base1904 = false

    static func read(_ zip: ZipReader) -> String {
        let s = Sheets()
        if let d = zip.read("xl/sharedStrings.xml") { s.isShared = true; s.run(d); s.isShared = false }
        if let d = zip.read("xl/styles.xml") { s.dateStyles = dates(d) }
        s.base1904 = ["1", "true"].contains(zip.read("xl/workbook.xml").flatMap { XMLText.elements($0, ["workbookPr"]).first?["date1904"] } ?? "")
        var target: [String: String] = [:]
        for r in zip.read("xl/_rels/workbook.xml.rels").map({ XMLText.elements($0, ["Relationship"]) }) ?? [] {
            if let id = r["Id"], let t = r["Target"] { target[id] = t.hasPrefix("/") ? String(t.dropFirst()) : "xl/" + t }
        }
        return (zip.read("xl/workbook.xml").map { XMLText.elements($0, ["sheet"]) } ?? []).compactMap { sheet in
            guard let path = sheet["r:id"].flatMap({ target[$0] }), let d = zip.read(path) else { return nil }
            s.rows = []
            s.run(d)
            return "— Blatt „\(sheet["name"] ?? "")“ —\n" + (s.rows.isEmpty ? "(leer)" : s.rows.joined(separator: "\n"))
        }.joined(separator: "\n\n")
    }
    private static func dates(_ styles: Data) -> Set<Int> {
        var custom: Set<Int> = []
        for f in XMLText.elements(styles, ["numFmt"]) {
            let code = (f["formatCode"] ?? "").replacingOccurrences(of: #""[^"]*"|\[[^\]]*\]|\\."#, with: "", options: .regularExpression).lowercased()
            if let id = f["numFmtId"].flatMap({ Int($0) }), code.contains(where: { "dyhs".contains($0) }) { custom.insert(id) }
        }
        // Nur die Formate der Zellen (cellXfs), nicht die der Vorlagen (cellStyleXfs)
        let xml = String(decoding: styles, as: UTF8.self)
        guard let r = xml.range(of: #"(?s)<(\w+:)?cellXfs\b.*?</(\w+:)?cellXfs>"#, options: .regularExpression) else { return [] }
        let body = Data(("<x>" + xml[r].replacingOccurrences(of: #"(</?)\w+:"#, with: "$1", options: .regularExpression) + "</x>").utf8)
        return Set(XMLText.elements(body, ["xf"]).enumerated().compactMap { i, x in
            guard let id = x["numFmtId"].flatMap({ Int($0) }) else { return nil }
            return (14...22).contains(id) || (45...47).contains(id) || custom.contains(id) ? i : nil
        })
    }
    private func date(_ v: String) -> String? {
        guard let n = Double(v), n >= 0, n < 200_000 else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "de_DE"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = n < 1 ? "HH:mm" : n == n.rounded() ? "dd.MM.yyyy" : "dd.MM.yyyy HH:mm"
        // Tag 0 ist der 30.12.1899 bzw. (alte Mac-Dateien) der 1.1.1904
        return f.string(from: Date(timeIntervalSince1970: ((n - (base1904 ? 24_107 : 25_569)) * 86_400).rounded()))
    }
    private func run(_ d: Data) { let p = XMLParser(data: d); p.shouldResolveExternalEntities = false; p.delegate = self; p.parse() }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        switch XMLText.local(e) {
        case "si": text = ""
        case "row": row = [:]; col = 0
        case "c":
            text = ""; type = a["t"] ?? ""; style = a["s"].flatMap { Int($0) } ?? 0
            let letters = (a["r"] ?? "").prefix { $0.isLetter }.uppercased()
            col = letters.isEmpty ? col + 1 : letters.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
        case "rPh": phonetic = true
        case "v", "t": collecting = !phonetic
        case "f": inFormula = true
        default: break
        }
    }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        switch XMLText.local(e) {
        case "v", "t": collecting = false
        case "f": inFormula = false
        case "rPh": phonetic = false
        case "si": if isShared { shared.append(text) }
        case "c":
            var v = text
            if type == "s" { v = Int(text).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "" }
            if type == "b" { v = text == "1" ? "WAHR" : "FALSCH" }
            if type.isEmpty || type == "n", dateStyles.contains(style), let d = date(v) { v = d }
            if v.isEmpty, !formula.isEmpty { v = "=" + formula }   // noch nie berechnet
            formula = ""
            if !v.isEmpty { row[col] = v.replacingOccurrences(of: "\n", with: " ") }
        case "row":
            if let last = row.keys.max(), last <= 500 { rows.append((1...last).map { row[$0] ?? "" }.joined(separator: "\t")) }
        default: break
        }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if collecting { text += s } else if inFormula { formula += s } }
}
