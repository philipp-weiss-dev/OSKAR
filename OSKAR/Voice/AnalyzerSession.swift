import AVFoundation
import Speech

/// Neue Apple-Spracherkennung (SpeechAnalyzer + SpeechTranscriber, ab macOS/iOS 26) – komplett lokal,
/// genauer und schneller als SFSpeechRecognizer. Eine Sitzung pro Zuhören.
@available(macOS 26.0, iOS 26.0, *)
@MainActor
final class AnalyzerSession {
    /// Bekommt die Puffer aus dem Mikrofon-Tap (Audio-Thread), wandelt sie ins Analyzer-Format und reicht sie weiter.
    final class Feeder: @unchecked Sendable {
        private let input: AsyncStream<AnalyzerInput>.Continuation
        private let target: AVAudioFormat
        private var converter: AVAudioConverter?

        init(input: AsyncStream<AnalyzerInput>.Continuation, target: AVAudioFormat) {
            self.input = input
            self.target = target
        }

        private var count = 0

        func append(_ buffer: AVAudioPCMBuffer) {
            #if DEBUG
            count += 1
            if count == 1 { print("[OSKAR.Sprache] erster Puffer: \(buffer.format) → \(target)"); fflush(stdout) }
            #endif
            if buffer.format == target { input.yield(AnalyzerInput(buffer: buffer)); return }
            if converter == nil || converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: target)
            }
            guard let converter else { return }
            let ratio = target.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        }

        func finish() { input.finish() }
    }

    let feeder: Feeder
    /// Sprache dieser Sitzung (z. B. "en-US") – beim mehrsprachigen Zuhören laufen mehrere Sitzungen parallel.
    let language: String
    var onText: ((String) -> Void)?
    var onError: ((Error) -> Void)?

    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private let stream: AsyncStream<AnalyzerInput>
    private var resultsTask: Task<Void, Never>?
    private var finalized = ""
    private var volatile = ""
    var text: String { (finalized + volatile).trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Dieselben Wörter mit Zeiten (Sekunden ab dem ersten Ton) – nur mit `timed`, zum Zuordnen der Stimmen.
    var words: [SpeakerTimeline.Word] { finalWords + volatileWords }
    private var finalWords: [SpeakerTimeline.Word] = []
    private var volatileWords: [SpeakerTimeline.Word] = []
    /// Sicherheit der Erkennung (gewichtet nach Zeichen): (fertige Ergebnisse) + (laufendes Ergebnis).
    private var confFinal = (sum: 0.0, chars: 0)
    private var confVolatile = (sum: 0.0, chars: 0)
    /// Mittlere Sicherheit 0…1, nil, solange nichts bewertet ist.
    var confidence: Double? {
        let n = confFinal.chars + confVolatile.chars
        return n == 0 ? nil : (confFinal.sum + confVolatile.sum) / Double(n)
    }

    private static func score(_ t: AttributedString) -> (sum: Double, chars: Int) {
        var sum = 0.0, chars = 0
        for run in t.runs {
            guard let c = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else { continue }
            let n = t[run.range].characters.count
            sum += c * Double(n); chars += n
        }
        return (sum, chars)
    }

    private static func words(_ t: AttributedString, after last: Double) -> [SpeakerTimeline.Word] {
        var out: [SpeakerTimeline.Word] = [], last = last
        for run in t.runs {
            let range = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self]
            let start = range?.start.seconds ?? last, end = range?.end.seconds ?? last
            out.append(.init(text: String(t[run.range].characters), start: start, end: end))
            last = end
        }
        return out
    }

    private static var downloading = false

    /// Liefert eine Sitzung, wenn Gerät und Sprache unterstützt werden und das Sprachmodell installiert ist.
    /// Fehlt das Modell, startet der Download im Hintergrund und es gibt `nil` (dieses Mal greift der alte Erkenner).
    /// `fast`: Zwischenergebnisse sofort statt nach mehreren Sekunden (etwas ungenauer) – fürs Telefonat, wo jede Pause zählt.
    /// `timed`: zusätzlich Zeiten je Wort (`words`).
    static func make(language: String, fast: Bool = false, timed: Bool = false) async -> AnalyzerSession? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language))
        else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: fast ? [.volatileResults, .fastResults] : [.volatileResults],
                                            attributeOptions: timed ? [.transcriptionConfidence, .audioTimeRange] : [.transcriptionConfidence])
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            break
        case .supported, .downloading:
            download(for: transcriber)
            return nil
        default:
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
        return AnalyzerSession(transcriber: transcriber, format: format, language: language, timed: timed)
    }

    private static func download(for transcriber: SpeechTranscriber) {
        guard !downloading else { return }
        downloading = true
        Task {
            defer { downloading = false }
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
            } catch {
                #if DEBUG
                print("[OSKAR.Sprache] Sprachmodell-Download fehlgeschlagen: \(error)")
                #endif
            }
        }
    }

    private let timed: Bool

    private init(transcriber: SpeechTranscriber, format: AVAudioFormat, language: String, timed: Bool) {
        self.language = language
        self.timed = timed
        self.transcriber = transcriber
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.stream = stream
        self.feeder = Feeder(input: input, target: format)
    }

    /// Nach `flush` erfindet das Modell aus Rauschen oder Musik gern ein „you“ – solche Stücke fallen weg,
    /// auf Englisch nur, wenn seither keine Stimme zu hören war.
    var quietSinceFlush: (() -> Bool)?
    private var flushed = false

    /// Alles bisher Gehörte sofort fertig auswerten, ohne die Sitzung zu beenden. Zerlegt den Satz an dieser Stelle,
    /// kostet also Genauigkeit – für den endgültigen Text besser eine zweite Sitzung ohne `flush` mitlaufen lassen.
    func flush() async {
        try? await analyzer.finalize(through: nil)
        flushed = true
    }

    private static func isInvented(_ piece: String) -> Bool {
        piece.lowercased().components(separatedBy: CharacterSet.letters.inverted).allSatisfy { ["", "you", "thank"].contains($0) }
    }

    /// Startet Ergebnis-Empfang und Analyse im Hintergrund; Fehler kommen über `onError`.
    func start() {
        resultsTask = Task { @MainActor [weak self, transcriber] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    var piece = String(result.text.characters)
                    if self.flushed, Self.isInvented(piece), !self.language.hasPrefix("en") || self.quietSinceFlush?() == true { continue }
                    // Nach dem Zerlegen fehlt das Leerzeichen zwischen den Stücken
                    if self.flushed, let a = self.finalized.last, !a.isWhitespace, let b = piece.first, b.isLetter || b.isNumber { piece = " " + piece }
                    let sc = Self.score(result.text)
                    var words = self.timed ? Self.words(result.text, after: self.finalWords.last?.end ?? 0) : []
                    if piece.first == " ", let w = words.first, w.text.first != " " { words[0].text = " " + w.text }
                    if result.isFinal {
                        self.finalWords += words
                        self.volatileWords = []
                        self.finalized += piece
                        self.volatile = ""
                        self.confFinal = (self.confFinal.sum + sc.sum, self.confFinal.chars + sc.chars)
                        self.confVolatile = (0, 0)
                    } else {
                        self.volatile = piece
                        self.volatileWords = words
                        self.confVolatile = sc
                    }
                    self.onText?(self.text)
                }
            } catch {
                if !Task.isCancelled { self?.onError?(error) }
            }
        }
        let analyzer = analyzer, stream = stream
        Task { @MainActor [weak self] in
            do { try await analyzer.start(inputSequence: stream) } catch { self?.onError?(error) }
        }
    }

    /// Hing die Auswertung beim Beenden? Dann ist `text` womöglich unvollständig.
    private(set) var timedOut = false

    /// Beendet die Eingabe, wartet (höchstens `limit` Sekunden) auf das endgültige Ergebnis und liefert den Text.
    func finish(limit: Double = 2) async -> String {
        feeder.finish()
        let analyzer = analyzer
        var done = false
        Task {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            await resultsTask?.value
            done = true
        }
        // Nicht auf den Abbruch selbst warten: Hängt die Auswertung, hängt er mit
        let deadline = Date().addingTimeInterval(limit)
        while !done, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        if !done {
            timedOut = true
            resultsTask?.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        onText = nil
        onError = nil
        return text
    }

    func cancel() {
        feeder.finish()
        onText = nil
        onError = nil
        resultsTask?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}
