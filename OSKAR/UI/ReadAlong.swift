#if os(macOS)
import AVFoundation
import Speech

/// Verfolgt beim Vorlesen eines Textes per Spracherkennung (auf dem Gerät), wo man gerade ist.
/// Die erkannten Wörter werden vorwärts im Text gesucht – so läuft der Text genau mit statt geschätzt.
@MainActor
final class ReadAlong {
    /// Zeichenposition des zuletzt erkannten Worts im Text.
    private(set) var position: Double = 0
    /// Wann zuletzt ein Wort zugeordnet wurde (zum Erkennen, ob die Erkennung gerade mitkommt).
    private(set) var lastMatch: Date?
    var onMove: ((Double) -> Void)?

    private let words: [(word: String, offset: Int)]
    private var cursor = 0
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de-DE"))
    private var running = false

    init(text: String) {
        var list: [(String, Int)] = []
        let rx = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)
        let ns = text as NSString
        for m in rx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            list.append((Self.norm(ns.substring(with: m.range)), m.range.location))
        }
        words = list
    }

    static func norm(_ w: String) -> String {
        w.lowercased().folding(options: [.diacriticInsensitive], locale: Locale(identifier: "de_DE"))
    }

    /// Ab dieser Zeichenposition weitersuchen (z. B. nach Klick auf einen Satz).
    func jump(to offset: Double) {
        cursor = words.firstIndex { Double($0.offset) >= offset } ?? cursor
        position = offset
    }

    func start() {
        guard !running, let recognizer, recognizer.isAvailable else { return }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { if status == .authorized { self.begin() } }
        }
    }

    private func begin() {
        guard !running else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buf, _ in
            self?.request?.append(buf)
        }
        do { try engine.start() } catch { input.removeTap(onBus: 0); return }
        running = true
        newRequest()
    }

    /// Erkennungs-Aufträge sind zeitlich begrenzt – nach dem Ende einfach einen neuen beginnen.
    private func newRequest() {
        guard running, let recognizer else { return }
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req
        var seen = 0
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.running else { return }
                if let result {
                    let heard = result.bestTranscription.segments.map { Self.norm($0.substring) }
                    if heard.count > seen { self.match(Array(heard.suffix(min(4, heard.count)))); seen = heard.count }
                    if result.isFinal { self.newRequest() }
                } else if error != nil {
                    self.newRequest()
                }
            }
        }
    }

    /// Letzte erkannte Wörter vorwärts im Text suchen (bis ~40 Wörter voraus, ein Stück zurück erlaubt).
    private func match(_ heard: [String]) {
        guard let last = heard.last, last.count >= 2 else { return }
        let from = max(0, cursor - 6), to = min(words.count, cursor + 40)
        guard from < to else { return }
        var best: (index: Int, score: Int)?
        for i in from..<to where words[i].word == last {
            // Vorherige erkannte Wörter, die direkt davor im Text stehen, zählen mit
            var score = 1
            for (k, w) in heard.dropLast().reversed().enumerated() where i - k - 1 >= 0 && words[i - k - 1].word == w { score += 1 }
            // Nähe zur bisherigen Stelle bevorzugen
            let distance = abs(i - cursor)
            if best == nil || score > best!.score || (score == best!.score && distance < abs(best!.index - cursor)) {
                best = (i, score)
            }
        }
        // Weit voraus nur mit Bestätigung durch ein weiteres Wort – sonst springt der Text bei häufigen Wörtern
        guard let b = best, b.score >= 2 || b.index - cursor <= 6 else { return }
        cursor = b.index + 1
        position = Double(words[b.index].offset)
        lastMatch = Date()
        onMove?(position)
    }

    func stop() {
        guard running else { return }
        running = false
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
#endif
