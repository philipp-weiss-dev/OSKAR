#if os(macOS)
import AVFoundation
import Speech
import os

/// Lokale Spracherkennung für Telefonate – auf einem laufenden Tonstrom. Liefert den Text des laufenden Abschnitts;
/// `cut()` beginnt einen neuen (nach jeder erkannten Äußerung). Ab macOS 26 SpeechAnalyzer, sonst SFSpeechRecognizer.
@MainActor
final class CallTranscriber {
    /// Text seit dem letzten `cut()`.
    var onText: ((String) -> Void)?
    /// Der Erkenner hat den Abschnitt von sich aus abgeschlossen – jetzt verarbeiten (danach `cut()`).
    var onFinal: (() -> Void)?
    private(set) var available = false

    /// Wohin die Mikrofonpuffer gehen – wird vom Tap-Thread gelesen.
    private final class Sink: @unchecked Sendable {
        private var lock = os_unfair_lock()
        private var target: ((AVAudioPCMBuffer) -> Void)?
        func set(_ t: ((AVAudioPCMBuffer) -> Void)?) { os_unfair_lock_lock(&lock); target = t; os_unfair_lock_unlock(&lock) }
        func append(_ b: AVAudioPCMBuffer) {
            os_unfair_lock_lock(&lock); let t = target; os_unfair_lock_unlock(&lock)
            t?(b)
        }
    }
    private let sink = Sink()
    private var stopped = false

    // SpeechAnalyzer (als Closure, gespeicherte Properties dürfen keine @available-Typen haben)
    private var analyzerCancel: (() -> Void)?
    private var fullText = ""
    private var consumed = 0

    // SFSpeechRecognizer
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    /// Start der laufenden Anfrage und ob sie schon Text geliefert hat.
    private var requestStarted = Date()
    private var requestHadText = false
    /// Sofortige Fehler ohne jeden Text in Folge (Diktat aus, Modell fehlt, kein Zugriff …).
    private var quickFailures = 0

    /// Audio-Thread.
    nonisolated func append(_ buffer: AVAudioPCMBuffer) { sink.append(buffer) }

    /// Einmal pro Sitzung (nach `stop()` nicht wiederverwenden).
    func start(language: String, fast: Bool = false) async {
        self.fast = fast
        guard !stopped else { return }
        if #available(macOS 26.0, *), let session = await AnalyzerSession.make(language: language, fast: fast) {
            guard !stopped else { session.cancel(); return }
            session.onText = { [weak self] text in self?.analyzerText(text) }
            session.onError = { error in SpotifyService.log("Anruf: Spracherkennung (Analyzer) – \(error.localizedDescription)") }
            let feeder = session.feeder
            sink.set { feeder.append($0) }
            analyzerCancel = { session.cancel() }
            analyzerFlush = { await session.flush() }
            session.start()
            available = true
            SpotifyService.log("Anruf: Mitschrift über SpeechAnalyzer (\(language)).")
            return
        }
        guard !stopped else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            SpotifyService.log("Anruf: Spracherkennung nicht erlaubt – ohne Mitschrift und Sprachbefehle.")
            available = false
            return
        }
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: language)), r.isAvailable else {
            SpotifyService.log("Anruf: keine Spracherkennung für \(language) – ohne Mitschrift und Sprachbefehle.")
            available = false
            return
        }
        recognizer = r
        available = true
        startRequest()
        SpotifyService.log("Anruf: Mitschrift über SFSpeechRecognizer (\(language)\(r.supportsOnDeviceRecognition ? ", lokal" : "")).")
    }

    private var fast = false
    private var analyzerFlush: (() async -> Void)?

    /// Sprechpause: das bisher Gehörte sofort fertig auswerten. false = kann diese Erkennung nicht.
    func flush() async -> Bool {
        guard let analyzerFlush else { return false }
        await analyzerFlush()
        return true
    }

    /// Neuer Abschnitt – das bisher Erkannte ist verarbeitet.
    func cut() {
        if analyzerCancel != nil {
            consumed = fullText.count
        } else if recognizer != nil, requestHadText {
            // Hat die laufende Anfrage noch nichts erkannt, gibt es nichts abzuschließen – kein Neustart
            startRequest()
        }
    }

    func stop() {
        stopped = true
        sink.set(nil)
        analyzerCancel?()
        analyzerCancel = nil
        analyzerFlush = nil
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        recognizer = nil
        onText = nil
        onFinal = nil
        fullText = ""
        consumed = 0
    }

    // MARK: SpeechAnalyzer

    private func analyzerText(_ text: String) {
        fullText = text
        guard text.count > consumed else { return }
        var rest = Substring(text.dropFirst(consumed))
        // Hat sich das Ende des schon Verarbeiteten noch verschoben, nicht mitten im Wort beginnen.
        // Nicht bei `fast`: Dort ist vor dem Schnitt fertig ausgewertet, und ein neuer Satz beginnt ohne Leerzeichen –
        // sonst ginge sein erstes Wort verloren („Nein, …“).
        if !fast, consumed > 0, let first = rest.first, !first.isWhitespace,
           let prev = text.dropFirst(consumed - 1).first, !prev.isWhitespace {
            rest = rest.drop { !$0.isWhitespace }
        }
        onText?(rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: SFSpeechRecognizer

    private func startRequest() {
        guard let recognizer, !stopped else { return }
        generation += 1
        let gen = generation
        request?.endAudio()
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.taskHint = .dictation
        request = req
        requestStarted = Date()
        requestHadText = false
        sink.set { req.append($0) }
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failure = error
            Task { @MainActor in
                guard let self, gen == self.generation, !self.stopped else { return }
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.requestHadText = true
                    self.quickFailures = 0
                }
                if let text { self.onText?(text) }
                guard isFinal || failure != nil else { return }
                if let failure, !self.requestHadText {
                    // Fehler ohne Ergebnis: kein Abschnittsende melden. Kam er sofort, mit wachsender Pause neu
                    // versuchen und nach ein paar Fehlschlägen aufgeben (sonst endlose Neustart-Schleife)
                    self.retry(after: failure, gen: gen)
                    return
                }
                // Erkenner hat den Abschnitt von sich aus abgeschlossen (Zeitlimit, Fehler nach Text) → nahtlos weiter
                self.onFinal?()
                guard gen == self.generation else { return }
                try? await Task.sleep(for: .milliseconds(100))
                if gen == self.generation, !self.stopped { self.startRequest() }
            }
        }
    }

    private func retry(after error: Error, gen: Int) {
        // Lief die Anfrage eine Weile (z. B. lange Stille), ist das kein Dauerfehler – gleich weiter
        let quick = Date().timeIntervalSince(requestStarted) < 3
        quickFailures = quick ? quickFailures + 1 : 0
        if quickFailures >= 5 {
            SpotifyService.log("Anruf: Spracherkennung fällt wiederholt aus (\(error.localizedDescription)) – weiter ohne Mitschrift und Sprachbefehle.")
            available = false
            generation += 1
            sink.set(nil)
            request?.endAudio()
            task?.cancel()
            request = nil
            task = nil
            recognizer = nil
            return
        }
        let delay = quickFailures == 0 ? 0.1 : min(5, 0.2 * pow(2, Double(quickFailures - 1)))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, gen == self.generation, !self.stopped else { return }
            self.startRequest()
        }
    }
}
#endif
