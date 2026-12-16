import AVFoundation
import Speech

/// In welcher Sprache das Material einer eigenen Stimme gesprochen ist. Chatterbox übernimmt die Aussprache der Vorlage –
/// spricht die Stimme eine andere Sprache als ihr Material, bremst OSKAR den Akzent (cfg 0, Empfehlung der Chatterbox-Entwickler).
/// Wird einmal auf dem Gerät erkannt (Spracherkennung auf Deutsch und Englisch, die sicherere gewinnt) oder vom Nutzer gesetzt.
extension CloneVoice {
    struct MaterialLanguage: Codable, Equatable {
        var code: String      // "de", "en", …
        var manual: Bool      // vom Nutzer gesetzt → nicht neu erkennen
    }

    private var languageFile: URL { Self.folder.appendingPathComponent(id + ".lang.json") }

    var materialLanguage: MaterialLanguage? {
        guard let d = try? Data(contentsOf: languageFile) else { return nil }
        return try? JSONDecoder().decode(MaterialLanguage.self, from: d)
    }

    func setMaterialLanguage(_ l: MaterialLanguage?) {
        guard let l else { try? FileManager.default.removeItem(at: languageFile); return }
        try? JSONEncoder().encode(l).write(to: languageFile, options: .atomic)
    }

    /// Nach neuem Material: Erkanntes verwerfen (vom Nutzer Gesetztes bleibt).
    func materialChanged() {
        if materialLanguage?.manual != true { setMaterialLanguage(nil) }
    }

    static let materialLanguages: [(code: String, label: String)] = [
        ("de", "Deutsch"), ("en", "Englisch"), ("fr", "Französisch"), ("es", "Spanisch"), ("it", "Italienisch"),
        ("nl", "Niederländisch"), ("pt", "Portugiesisch"), ("pl", "Polnisch"), ("tr", "Türkisch"),
    ]
}

@MainActor
enum MaterialLanguageDetector {
    private static var running: Set<String> = []

    /// Sprache erkennen, falls noch unbekannt (im Hintergrund, einmal je Stimme).
    static func ensure(_ v: CloneVoice) {
        guard v.materialLanguage == nil, !running.contains(v.id) else { return }
        running.insert(v.id)
        Task {
            defer { running.remove(v.id) }
            if let code = await detect(v.file) {
                // Inzwischen vom Nutzer gesetzt? Dann nicht überschreiben.
                if v.materialLanguage == nil { v.setMaterialLanguage(.init(code: code, manual: false)) }
            }
        }
    }

    /// Deutsch oder Englisch – je nachdem, welche Erkennung sich sicherer ist. nil, wenn nichts zu erkennen war.
    static func detect(_ file: URL) async -> String? {
        guard await authorized() else { return nil }
        guard let excerpt = try? excerpt(of: file, seconds: 40) else { return nil }
        defer { try? FileManager.default.removeItem(at: excerpt) }
        async let de = score(excerpt, locale: "de-DE")
        async let en = score(excerpt, locale: "en-US")
        let (d, e) = await (de, en)
        #if DEBUG
        print("[OSKAR.Voice] Material-Sprache: de \(String(format: "%.2f", d)) · en \(String(format: "%.2f", e))")
        #endif
        guard max(d, e) > 0.2 else { return nil }
        return d >= e ? "de" : "en"
    }

    private static func authorized() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        default: return false
        }
    }

    /// Mittlere Sicherheit der erkannten Wörter (0 … 1), gewichtet mit ihrer Länge.
    private static func score(_ file: URL, locale: String) async -> Double {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: locale)), r.isAvailable else { return 0 }
        let req = SFSpeechURLRecognitionRequest(url: file)
        req.shouldReportPartialResults = false
        if r.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        return await withCheckedContinuation { c in
            var done = false
            var task: SFSpeechRecognitionTask?
            task = r.recognitionTask(with: req) { result, error in
                guard !done else { return }
                if let result, result.isFinal {
                    done = true
                    let segs = result.bestTranscription.segments
                    let chars = segs.reduce(0) { $0 + $1.substring.count }
                    let s = chars == 0 ? 0 : segs.reduce(0.0) { $0 + Double($1.confidence) * Double($1.substring.count) } / Double(chars)
                    c.resume(returning: s)
                } else if error != nil {
                    done = true
                    c.resume(returning: 0)
                }
            }
            _ = task
        }
    }

    /// Die ersten Sekunden als eigene Datei (Erkennung über das ganze Material dauert unnötig lange).
    private static func excerpt(of file: URL, seconds: Double) throws -> URL {
        let src = try AVAudioFile(forReading: file)
        let fmt = src.processingFormat
        let n = AVAudioFrameCount(min(Double(src.length), seconds * fmt.sampleRate))
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { throw CocoaError(.fileReadUnknown) }
        try src.read(into: buf, frameCount: n)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-lang-\(UUID().uuidString).wav")
        let f = try AVAudioFile(forWriting: out, settings: src.fileFormat.settings, commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
        try f.write(from: buf)
        return out
    }
}
