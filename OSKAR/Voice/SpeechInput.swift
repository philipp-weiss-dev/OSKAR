import AVFoundation
import Speech

/// Spracherkennung mit automatischem Ende nach einer Sprechpause. Ab macOS/iOS 26 über SpeechAnalyzer
/// (lokal, genauer), sonst über SFSpeechRecognizer (bevorzugt on-device).
@MainActor
final class SpeechInput {
    static let shared = SpeechInput()

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Error>?
    private var transcript = ""
    // SpeechAnalyzer-Sitzung (als Closures, weil gespeicherte Properties keine @available-Typen haben dürfen)
    private var analyzerFinish: (() async -> String)?
    private var analyzerCancel: (() -> Void)?
    var onPartial: ((String) -> Void)?
    /// Kurze Denkpause mitten in einem längeren Redezug – Gelegenheit für ein leises „mhm“ (Gesprächsmodus).
    var onBackchannelMoment: (() -> Void)?
    /// Nutzer sucht nach einem Wort und stockt („wie heißt das nochmal …“) – mit dem bisher Gesagten.
    var onWordSearch: ((String) -> Void)?
    private var wordSearchFor: String?
    /// Satz klingt fertig und ist kurz stabil – Gelegenheit, schon nachzuschlagen (Vorausdenken).
    var onLikelyComplete: ((String) -> Void)?
    /// Mikrofon hängt an der gemeinsamen Engine (Echounterdrückung im Gesprächsmodus).
    private var onHub = false
    private var lastHeardAt = Date()
    private var acousticCheck: Task<Void, Never>?
    private var pauseCheck: Task<Void, Never>?
    private var lastBackchannel = Date.distantPast
    private var nodCheck: Task<Void, Never>?
    private var lastNod = Date.distantPast
    private var nodSpacing = 4.0
    private var silenceBase = 1.4
    /// Kamera-Fernauslöser offen: Audio-Sitzung nicht umstellen und nach dem Zuhören nicht freigeben –
    /// sie trägt gleichzeitig den Videoton.
    var holdsAudioSession = false
    /// Läuft gerade eine Erkennung (jemand könnte sprechen)?
    var isHearing: Bool { continuation != nil }
    /// Zuhören, während OSKAR spricht (Gesprächsmodus): Schwarm bleibt im Sprechmodus, kein Aufgeben nach 8 s.
    private var bargeIn = false
    /// Mit „Hey Oskar“ gestartet: Nur was nach der Anrede kommt, gilt als gesagt.
    private var afterWakeWord = false
    /// Wann der Nutzer angefangen hat zu sprechen (für „OSKAR übernimmt nach langem Monolog“).
    private var utteranceStart: Date?
    /// Nach so vielen Sekunden Redezeit darf OSKAR an der nächsten Satzgrenze übernehmen (nil = nie).
    private var takeoverAfter: Double?
    /// Hat OSKAR das Zuhören beendet, um selbst das Wort zu ergreifen?
    private(set) var endedByTakeover = false

    // Selbstregelnde Pegel-Anzeige: Grundrauschen und Spitzen werden mitgeführt, damit der Schwarm
    // auf jedem Gerät gleich stark reagiert (iPhone/iPad liefern im Messmodus ohne Verstärkung viel leiser).
    private var noiseFloor: Float = -60
    private var peak: Float = -35
    private var levelLog = 0

    static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        #if os(iOS)
        let mic = await AVAudioApplication.requestRecordPermission()
        #else
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        #endif
        return speech && mic
    }

    /// Hört zu, bis der Nutzer ~1,4 s schweigt, und liefert den erkannten Text.
    /// `afterWakeWord`: „Hey Oskar“ hat das Zuhören gestartet – der Ton davor zählt mit, die Anrede selbst nicht.
    func listen(language: String = Prefs.language, silence: Double = 1.4, bargeIn: Bool = false, takeoverAfter: Double? = nil,
                afterWakeWord: Bool = false) async throws -> String {
        guard await Self.requestPermissions() else {
            throw NSError(domain: "OSKAR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Mikrofon- oder Spracherkennungszugriff fehlt."])
        }
        cancel()
        self.bargeIn = bargeIn
        self.takeoverAfter = takeoverAfter
        self.afterWakeWord = afterWakeWord
        utteranceStart = nil
        endedByTakeover = false
        // Mehrsprachig: je Sprache ein Erkenner, alle hören dasselbe – der sicherste gewinnt
        var analyzers: [AnyObject] = []
        if #available(macOS 26.0, iOS 26.0, *) {
            for lang in Self.listenLanguages(primary: language) {
                if let s = await AnalyzerSession.make(language: lang) { analyzers.append(s) }
            }
        }
        let analyzer: AnyObject? = analyzers.first
        let recognizer: SFSpeechRecognizer?
        if analyzer == nil {
            guard let r = SFSpeechRecognizer(locale: Locale(identifier: language)), r.isAvailable else {
                throw NSError(domain: "OSKAR", code: 11, userInfo: [NSLocalizedDescriptionKey: "Spracherkennung für \(language) nicht verfügbar."])
            }
            recognizer = r
        } else {
            recognizer = nil
        }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if holdsAudioSession, session.category == .playAndRecord {
            // Kamera hält die Sitzung (playAndRecord) – unverändert lassen, sonst reißt der Videoton ab
        } else if bargeIn || SpeechOutput.shared.conversationAudio {
            // Gesprächsmodus: Sprechen und Zuhören gleichzeitig, mit Echounterdrückung (voiceChat)
            if session.category != .playAndRecord || session.mode != .voiceChat {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            }
        } else {
            // duckOthers: laufende Musik wird beim Zuhören nur leiser (bessere Erkennung), nie pausiert.
            // allowBluetoothA2DP: sonst schaltet iOS die Ausgabe von Bluetooth-Kopfhörern weg – Spotify pausiert dann.
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        }
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        transcript = ""
        if !bargeIn { Listener.reset() }
        silenceBase = silence
        noiseFloor = -60; peak = -35; levelLog = 0
        TurnAudio.shared.reset()
        if SmartTurn.shared.available == false { SmartTurn.shared.load() }
        #if os(macOS)
        if Prefs.lipTurnCue, SpeechOutput.shared.conversationAudio { MouthWatch.shared.start() }
        #endif

        if #available(macOS 26.0, iOS 26.0, *), !analyzers.isEmpty {
            return try await listen(with: analyzers.compactMap { $0 as? AnalyzerSession }, silence: silence)
        }
        detectedLanguage = language
        guard let recognizer else { throw CancellationError() }
        #if DEBUG
        print("[OSKAR.Sprache] SFSpeechRecognizer aktiv"); fflush(stdout)
        #endif

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        request = req

        try startEngine { buffer in req.append(buffer) }

        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.heard(result.bestTranscription.formattedString)
                        if result.isFinal { self.complete(nil) }
                    } else if error != nil {
                        self.complete(self.transcript.isEmpty ? error : nil)
                    }
                }
            }
            // Wenn gar nichts gesagt wird, nach 8 s aufgeben (beim Dazwischenreden beendet der Aufrufer)
            armSilenceTimer(bargeIn ? 600 : 8)
        }
    }

    /// In welcher Sprache zuletzt gesprochen wurde (z. B. "en-US") – beim mehrsprachigen Zuhören erkannt.
    private(set) var detectedLanguage: String?
    /// Zu welchem Text `detectedLanguage` gehört (damit getippte Fragen nicht die Sprache der letzten gesprochenen erben).
    private(set) var detectedFor = ""

    /// Sprachen, in denen gleichzeitig zugehört wird: die erwartete zuerst, dann die eingestellten weiteren.
    static func listenLanguages(primary: String) -> [String] {
        var out = [primary]
        for l in Prefs.listenLanguages where !out.contains(where: { $0.prefix(2) == l.prefix(2) }) { out.append(l) }
        return Array(out.prefix(4))
    }

    /// Welche Sitzung gilt? Die erwartete Sprache, außer eine andere ist deutlich sicherer.
    @available(macOS 26.0, iOS 26.0, *)
    private static func best(_ sessions: [AnalyzerSession]) -> AnalyzerSession? {
        guard var best = sessions.first else { return nil }
        for s in sessions.dropFirst() where !s.text.isEmpty {
            guard let c = s.confidence else { continue }
            let b = best.text.isEmpty ? -1 : (best.confidence ?? 0.5)
            if c > b + 0.08 { best = s }
        }
        return best
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func listen(with sessions: [AnalyzerSession], silence: Double) async throws -> String {
        for session in sessions {
            session.onText = { [weak self] _ in
                guard let self, self.continuation != nil, let b = Self.best(sessions) else { return }
                self.heard(b.text)
            }
            session.onError = { [weak self] error in
                #if DEBUG
                print("[OSKAR.Sprache] SpeechAnalyzer-Fehler (\(session.language)): \(error)")
                #endif
                // Fällt eine Nebensprache aus, weiter mit den anderen
                guard session === sessions.first else { return }
                self?.complete(self?.transcript.isEmpty == false ? nil : error)
            }
        }
        analyzerFinish = { [weak self] in
            for s in sessions { _ = await s.finish() }
            let b = Self.best(sessions)
            self?.detectedLanguage = b?.language
            let text = self?.withoutWakeWord(b?.text ?? "") ?? ""
            self?.detectedFor = text
            #if DEBUG
            print("[OSKAR.Sprache] " + sessions.map { "\($0.language) \(String(format: "%.2f", $0.confidence ?? -1)) „\($0.text.prefix(40))“" }.joined(separator: " · ")
                  + " → \(b?.language ?? "-")")
            #endif
            return text
        }
        analyzerCancel = { for s in sessions { s.cancel() } }
        // Mikrofon zuerst starten: Puffer landen im Stream, bis der Analyzer sie abholt.
        // `start` darf nicht vorher abgewartet werden – es kann auf die erste Eingabe warten.
        let feeders = sessions.map(\.feeder)
        do {
            try startEngine { buffer in for f in feeders { f.append(buffer) } }
        } catch {
            analyzerFinish = nil
            analyzerCancel = nil
            for s in sessions { s.cancel() }
            teardown()
            throw error
        }
        #if DEBUG
        print("[OSKAR.Sprache] SpeechAnalyzer aktiv"); fflush(stdout)
        #endif
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            armSilenceTimer(bargeIn ? 600 : 8)
            for s in sessions { s.start() }
        }
    }

    private func withoutWakeWord(_ text: String) -> String {
        afterWakeWord ? WakeWord.command(in: text) ?? "" : text
    }

    private func startEngine(_ sink: @escaping (AVAudioPCMBuffer) -> Void) throws {
        // Warten auf „Hey Oskar“ endet hier; der schon gehörte Anfang des Satzes kommt vor dem ersten neuen Ton
        let early = WakeWord.shared.handOver()
        if afterWakeWord { early.forEach(sink) }
        // Gesprächsmodus mit Echounterdrückung: an der gemeinsamen Engine hören, damit OSKARs Stimme herausgerechnet wird
        if AudioHub.shared.voiceProcessing {
            let hub = AudioHub.shared
            let input = hub.engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                sink(buffer)
                TurnAudio.shared.append(buffer)
                let db = Self.decibels(buffer)
                Task { @MainActor in self.feedLevel(db) }
            }
            try hub.use("mic")
            onHub = true
            if !bargeIn { SwarmSignal.shared.mode = .listening }
            return
        }
        let input = engine.inputNode
        #if os(macOS)
        // Bei Bluetooth-Kopfhörern über das Mac-Mikrofon zuhören – sonst rutschen sie in den dumpfen Headset-Modus.
        // Nach dem Umstellen kennt nur inputFormat das aktuelle Gerät, outputFormat zeigt evtl. noch das vorige.
        MicChoice.apply(to: input.audioUnit)
        let format = input.inputFormat(forBus: 0)
        #else
        let format = input.outputFormat(forBus: 0)
        #endif
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink(buffer)
            TurnAudio.shared.append(buffer)
            let db = Self.decibels(buffer)
            Task { @MainActor in self.feedLevel(db) }
        }
        engine.prepare()
        try engine.start()
        if !bargeIn { SwarmSignal.shared.mode = .listening }
    }

    func stop() { complete(nil) }

    func cancel() {
        silenceTimer?.cancel()
        acousticCheck?.cancel()
        pauseCheck?.cancel()
        nodCheck?.cancel()
        task?.cancel()
        analyzerCancel?()
        analyzerCancel = nil
        analyzerFinish = nil
        teardown()
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    /// Wie lange nach der letzten Silbe gewartet wird, bevor das Zuhören endet – sofort bewertet am bisher Gesagten:
    /// mitten im Satz („… und“, „weil“, „ähm“) deutlich länger, nach einem fertigen Satz kürzer.
    private func endpointDelay(_ text: String, base: Double) -> Double {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, utteranceStart == nil { utteranceStart = Date() }
        let shape = Self.utteranceShape(t)
        // Langer Monolog und Satz fertig → OSKAR darf übernehmen (wie ein Gesprächspartner, der einhakt)
        if let limit = takeoverAfter, let start = utteranceStart, Date().timeIntervalSince(start) > limit, shape == .complete {
            endedByTakeover = true
            return 0.45
        }
        endedByTakeover = false
        // Wer mitten im Satz länger nachdenkt, bekommt mehr Zeit (gelernt aus den eigenen Pausen)
        let thinker = TurnTiming.typicalPause.map { min(1.8, $0 + 0.2) } ?? 0
        switch shape {
        case .complete: return max(0.55, base * 0.5, min(0.9, thinker * 0.6))
        case .open: return max(base * 0.85, thinker)
        case .incomplete: return max(2.2, base * 1.8)
        }
    }

    /// Neuer Text der Erkennung: merken, Takt messen, Turn-Ende neu bewerten.
    private func heard(_ raw: String) {
        let text = withoutWakeWord(raw)
        if afterWakeWord, text.isEmpty { return }   // erst die Anrede – weiter auf die Frage warten
        let changed = text != transcript
        transcript = text
        onPartial?(text)
        guard changed else { return }
        if utteranceStart == nil, !text.isEmpty {
            ClaudeClient.preconnect()   // TLS steht, bevor die Frage fertig ist
            if !bargeIn { SwarmSignal.shared.gesture(.perk) }   // jemand spricht – aufmerken
            #if os(macOS)
            CloneVoiceServer.shared.warmIfIdle()   // Stimme ins RAM holen, solange noch gesprochen wird
            #endif
        }
        if !bargeIn { Listener.heard(text) }
        TurnTiming.userSpoke(text)
        lastHeardAt = Date()
        let delay = endpointDelay(text, base: silenceBase)
        armSilenceTimer(delay)
        scheduleChecks(text, delay: delay)
    }

    /// Nach kurzer Stille genauer hinhören: Satzmelodie (Smart Turn), Mund (Kamera), Gelegenheit für „mhm“ oder Vorausdenken.
    private func scheduleChecks(_ text: String, delay: Double) {
        acousticCheck?.cancel()
        pauseCheck?.cancel()
        let shape = Self.utteranceShape(text)
        let heardAt = lastHeardAt
        acousticCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled, self.lastHeardAt == heardAt, self.continuation != nil else { return }
            if shape == .complete { self.onLikelyComplete?(text) }
            #if os(macOS)
            // Mund bewegt sich noch → nicht fertig, egal was die Stille sagt
            if Prefs.lipTurnCue, MouthWatch.shared.mouthMoving == true {
                self.armSilenceTimer(max(delay, 0.9))
                return
            }
            #endif
            guard shape != .incomplete, !self.bargeIn, let p = await SmartTurn.shared.probability() else { return }
            guard !Task.isCancelled, self.lastHeardAt == heardAt, self.continuation != nil else { return }
            if p > 0.75 {
                self.armSilenceTimer(0.05)            // klingt eindeutig fertig → sofort
            } else if p < 0.3 {
                self.armSilenceTimer(max(delay, 1.5)) // klingt nach „geht noch weiter“ → Zeit lassen
            }
        }
        // Wort auf der Zunge: nach kurzem Stocken einmal je Stelle anbieten
        if shape != .complete, !bargeIn, onWordSearch != nil, Humanity.isSearchingWord(text), wordSearchFor != text {
            let said = text
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.lastHeardAt == heardAt, self.continuation != nil else { return }
                self.wordSearchFor = said
                self.onWordSearch?(said)
            }
        }
        // Kurze Pause mitten im Erzählen → sichtbar nicken (häufiger und früher als das hörbare „mhm“)
        nodCheck?.cancel()
        if shape != .complete, !bargeIn, let start = utteranceStart, Date().timeIntervalSince(start) > 2.5,
           Date().timeIntervalSince(lastNod) > nodSpacing {
            nodCheck = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(380))
                guard let self, !Task.isCancelled, self.lastHeardAt == heardAt, self.continuation != nil else { return }
                self.lastNod = Date()
                self.nodSpacing = .random(in: 3.5...6)
                SwarmSignal.shared.gesture(.nod)
            }
        }
        // Längerer Redezug, Denkpause mitten im Satz → ab und zu ein leises „mhm“
        guard shape != .complete, onBackchannelMoment != nil, !bargeIn,
              let start = utteranceStart, Date().timeIntervalSince(start) > 7,
              Date().timeIntervalSince(lastBackchannel) > 9 else { return }
        pauseCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled, self.lastHeardAt == heardAt, self.continuation != nil else { return }
            self.lastBackchannel = Date()
            self.onBackchannelMoment?()
        }
    }

    enum UtteranceShape: Equatable { case complete, open, incomplete }

    /// Grobe, schnelle Einschätzung, ob ein Satz fertig ist – ohne Modell.
    static func utteranceShape(_ text: String) -> UtteranceShape {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .open }
        if t.hasSuffix(",") || t.hasSuffix("-") || t.hasSuffix("–") || t.hasSuffix("…") || t.hasSuffix("...") { return .incomplete }
        let words = t.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        guard let last = words.last else { return .open }
        // Zögern und Füllwörter am Ende: Der Satz geht weiter
        let hesitation: Set<String> = ["äh", "ähm", "öhm", "öh", "hm", "hmm", "em", "ehm", "uh", "um", "uhm", "erm"]
        // Wörter, nach denen im Deutschen/Englischen fast immer noch etwas kommt
        let continuing: Set<String> = [
            "und", "oder", "aber", "weil", "dass", "denn", "wenn", "ob", "sondern", "sowie", "bzw", "also", "damit", "obwohl", "falls", "bevor", "nachdem", "sodass",
            "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines", "kein", "keine", "mein", "meine", "meinen", "dein", "deine", "sein", "seine", "ihr", "ihre", "unser", "unsere",
            "zu", "zum", "zur", "mit", "von", "vom", "für", "auf", "in", "im", "an", "am", "bei", "beim", "nach", "über", "unter", "vor", "aus", "gegen", "ohne", "um", "bis", "durch", "zwischen", "wegen", "seit",
            "ich", "du", "er", "wir", "man", "mir", "mich", "dir", "dich", "uns",
            "ist", "sind", "bin", "bist", "war", "hat", "habe", "haben", "hast", "wird", "werde", "kann", "könnte", "soll", "sollte", "will", "möchte", "würde", "muss", "müsste", "darf",
            "sehr", "ganz", "so", "noch", "mal", "eher", "etwas", "irgendwie", "quasi", "sozusagen", "zum beispiel",
            "and", "or", "but", "because", "that", "which", "if", "so", "the", "a", "an", "to", "of", "with", "for", "in", "on", "at", "from", "my", "your", "our", "i", "we", "is", "are", "was", "would", "could", "should", "will", "can", "really", "very", "like",
        ]
        if hesitation.contains(last) || continuing.contains(last) { return .incomplete }
        if t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!") { return .complete }
        // Kurze Antworten und typische Satzenden sind fertig
        let closers: Set<String> = ["ja", "nein", "nee", "okay", "ok", "genau", "danke", "bitte", "stimmt", "richtig", "klar", "gut", "super", "stopp", "stop", "tschüss",
                                    "yes", "no", "yeah", "thanks", "please", "right", "sure", "fine"]
        if closers.contains(last) || words.count <= 2 { return .complete }
        return .open
    }

    private func armSilenceTimer(_ seconds: Double) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.complete(nil)
        }
    }

    private func complete(_ error: Error?) {
        guard let cont = continuation else { return }
        continuation = nil
        silenceTimer?.cancel()
        acousticCheck?.cancel()
        pauseCheck?.cancel()
        nodCheck?.cancel()
        if error == nil, !transcript.isEmpty, !bargeIn {
            TurnTiming.turnEnded()
            // Kurz nach dem Ende der Frage Luft holen – tiefer, wenn eine längere Antwort zu erwarten ist
            SwarmSignal.shared.gesture(.inhale(Listener.breathDepth(for: transcript)))
        }
        request?.endAudio()
        task?.finish()
        let finish = analyzerFinish
        analyzerFinish = nil
        analyzerCancel = nil
        teardown()
        if let error { cont.resume(throwing: error); return }
        guard let finish else { cont.resume(returning: transcript); return }
        // Analyzer: Mikrofon ist schon aus, jetzt noch das endgültige Ergebnis abholen (max. ~2 s).
        let soFar = transcript
        Task { @MainActor in
            let final = await finish()
            cont.resume(returning: final.isEmpty ? soFar : final)
        }
    }

    private func teardown() {
        if onHub {
            onHub = false
            AudioHub.shared.engine.inputNode.removeTap(onBus: 0)
            AudioHub.shared.release("mic")
        }
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request = nil
        task = nil
        if SwarmSignal.shared.mode == .listening { SwarmSignal.shared.mode = .idle }
        #if os(iOS)
        // Audio wieder freigeben (andere Apps bekommen ihre normale Lautstärke zurück)
        if !SpeechOutput.shared.isSpeaking && !holdsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    nonisolated private static func decibels(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return -100 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        return 20 * log10(sqrt(sum / Float(n)) + 1e-7)
    }

    /// Pegel relativ zu Grundrauschen und jüngsten Spitzen → 0…1 für den Schwarm.
    private func feedLevel(_ db: Float) {
        // Grundrauschen folgt nach unten sofort, nach oben nur langsam; Spitzen klingen langsam ab
        noiseFloor = db < noiseFloor ? db : noiseFloor + (db - noiseFloor) * 0.003
        peak = max(db, peak - 0.08)
        let range = max(14, peak - noiseFloor)
        let level = max(0, min(1, (db - noiseFloor - 4) / range))
        SwarmSignal.shared.level = max(SwarmSignal.shared.level, level)
        if level > 0.2, !bargeIn, utteranceStart != nil { TurnTiming.noteLoudness(Double(db - noiseFloor)) }
        #if DEBUG
        levelLog += 1
        if levelLog % 25 == 0 { print("[OSKAR.Pegel] dB \(Int(db)) Rauschen \(Int(noiseFloor)) Spitze \(Int(peak)) → \(String(format: "%.2f", level))"); fflush(stdout) }
        #endif
    }
}
