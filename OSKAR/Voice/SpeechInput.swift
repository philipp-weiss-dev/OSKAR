import AVFoundation
import Speech

/// Spracherkennung mit automatischem Ende, sobald jemand ausgeredet hat (`TurnEnd`). Ab macOS/iOS 26 über SpeechAnalyzer
/// (lokal, genauer), sonst über SFSpeechRecognizer (bevorzugt on-device).
@MainActor
final class SpeechInput {
    static let shared = SpeechInput()

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var watcher: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Error>?
    private var transcript = ""
    // SpeechAnalyzer-Sitzung (als Closures, weil gespeicherte Properties keine @available-Typen haben dürfen)
    private var analyzerFinish: (() async -> String)?
    private var analyzerCancel: (() -> Void)?
    /// Bisher Gehörtes sofort auswerten (nur die schnelle Erkennung).
    private var analyzerFlush: (() async -> Void)?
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
    /// Hört am Ton, wann zuletzt gesprochen wurde.
    private var clock = VoiceClock()
    private var began = Date()
    private var textAt = Date.distantPast
    /// Letzter Text, der von selbst kam (nicht durch `analyzerFlush`).
    private var lateTextAt = Date.distantPast
    private var resumedAfterText: Date?
    private var flushing = false
    /// Die laufende Pause.
    private var pause = Pause(from: .distantPast)
    private struct Pause {
        /// Ende der letzten Silbe.
        var from: Date
        var melody: [Float] = []
        var judged = 0
        var flushed = false, settled = false
        var nodded = false, hummed = false, searched = false
        var score: Float? { melody.isEmpty ? nil : melody.reduce(0, +) / Float(melody.count) }
    }
    private var likelyFor = ""
    private var lastBackchannel = Date.distantPast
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
    /// Sortiert andere Stimmen aus (nil = alle zählen).
    private var gate: VoiceGate?
    /// Letzter Text der alten Spracherkennung – eine neue Stimmbewertung kann ihn nachträglich gelten lassen.
    private var rawText = ""
    /// Beim letzten Zuhören wurde gesprochen, aber nicht von einer bekannten Stimme.
    private(set) var ignoredOthers = false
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

    /// Hört zu, bis der Nutzer ausgeredet hat, und liefert den erkannten Text.
    /// `silence`: Geduld (1,4 = normal) – wie lange wirklich gewartet wird, entscheidet `TurnEnd` nach Satzbau und Tonfall.
    /// `afterWakeWord`: „Hey Oskar“ hat das Zuhören gestartet – der Ton davor zählt mit, die Anrede selbst nicht.
    func listen(language: String = Prefs.language, silence: Double = 1.4, bargeIn: Bool = false, takeoverAfter: Double? = nil,
                afterWakeWord: Bool = false) async throws -> String {
        guard await Self.requestPermissions() else {
            throw NSError(domain: "OSKAR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Mikrofon- oder Spracherkennungszugriff fehlt."])
        }
        cancel()
        ignoredOthers = false
        rawText = ""
        gate = try KnownVoices.shared.gate()
        #if os(macOS)
        // Einen klingelnden Wecker darf jeder ausmachen
        gate?.free = { MacAlarms.shared.wants($0) }
        #endif
        self.bargeIn = bargeIn
        self.takeoverAfter = takeoverAfter
        self.afterWakeWord = afterWakeWord
        utteranceStart = nil
        endedByTakeover = false
        // Mehrsprachig: je Sprache ein Erkenner, alle hören dasselbe – der sicherste gewinnt
        // Je Sprache zwei Erkenner: Der genaue schreibt den endgültigen Text, meldet sich aber erst nach rund 11 s Ton.
        // Der schnelle schreibt laufend mit – für Anzeige, Dazwischenreden und das Satzende.
        var analyzers: [AnyObject] = [], quick: [AnyObject] = []
        if #available(macOS 26.0, iOS 26.0, *) {
            for lang in Self.listenLanguages(primary: language) {
                if let s = await AnalyzerSession.make(language: lang, timed: gate != nil) {
                    analyzers.append(s)
                    if let q = await AnalyzerSession.make(language: lang, fast: true, timed: gate != nil) { quick.append(q) }
                }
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
        clock = VoiceClock()
        began = Date(); textAt = .distantPast; lateTextAt = .distantPast
        resumedAfterText = nil; flushing = false; likelyFor = ""
        pause = Pause(from: .distantPast)
        TurnAudio.shared.reset()
        if SmartTurn.shared.available == false { SmartTurn.shared.load() }
        #if os(macOS)
        if Prefs.lipTurnCue, SpeechOutput.shared.conversationAudio { MouthWatch.shared.start() }
        #endif

        if #available(macOS 26.0, iOS 26.0, *), !analyzers.isEmpty {
            return try await listen(with: analyzers.compactMap { $0 as? AnalyzerSession }, quick: quick.compactMap { $0 as? AnalyzerSession })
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

        gate?.onChange = { [weak self] in self?.heardWhole() }
        try startEngine { buffer in req.append(buffer) }

        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.rawText = result.bestTranscription.formattedString
                        self.heardWhole()
                        if result.isFinal { self.complete(nil) }
                    } else if error != nil {
                        self.complete(self.transcript.isEmpty ? error : nil)
                    }
                }
            }
            watchTurn()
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

    /// Neuer Text (oder neue Stimmbewertung) bei der alten Spracherkennung, die keine Zeiten je Wort liefert.
    private func heardWhole() {
        guard continuation != nil, !rawText.isEmpty else { return }
        let text = withoutWakeWord(rawText)
        let mine = gate?.text(whole: text) ?? text
        ignoredOthers = gate?.turnedAway ?? false
        if gate != nil, mine.isEmpty { return }
        heard(mine)
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func listen(with sessions: [AnalyzerSession], quick: [AnalyzerSession]) async throws -> String {
        let gate = gate, clock = clock
        let live = quick.count == sessions.count ? quick : sessions
        let update: () -> Void = { [weak self] in
            guard let self, self.continuation != nil, let b = Self.best(live) else { return }
            guard let gate else { return self.heard(self.withoutWakeWord(b.text)) }
            let mine = gate.text(b.words, afterWakeWord: self.afterWakeWord, final: false)
            // Nur andere Stimmen: wie Stille behandeln
            if !mine.isEmpty || !self.transcript.isEmpty { self.heard(mine) }
        }
        gate?.onChange = update
        for session in live {
            session.onText = { _ in update() }
            session.quietSinceFlush = { clock.lastVoice.map { Date().timeIntervalSince($0) > 0.5 } ?? true }
        }
        analyzerFlush = {
            await withTaskGroup(of: Void.self) { group in
                for s in live { group.addTask { await s.flush() } }
            }
        }
        for session in sessions {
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
            for s in quick { s.cancel() }
            await withTaskGroup(of: Void.self) { group in
                for s in sessions { group.addTask { _ = await s.finish(limit: 1) } }
            }
            await gate?.timeline.finish()
            // Normal dauert das eine Zehntelsekunde. Hängt der genaue Erkenner, gilt der laufend mitgeschriebene Text.
            let b = Self.best(sessions.contains(where: \.timedOut) ? live : sessions)
            self?.detectedLanguage = b?.language
            let text: String
            if let gate, let b {
                text = gate.text(b.words, afterWakeWord: self?.afterWakeWord ?? false, final: true)
                self?.ignoredOthers = gate.turnedAway
            } else {
                text = self?.withoutWakeWord(b?.text ?? "") ?? ""
            }
            self?.detectedFor = text
            #if DEBUG
            print("[OSKAR.Sprache] " + sessions.map { "\($0.language) \(String(format: "%.2f", $0.confidence ?? -1)) „\($0.text.prefix(40))“" }.joined(separator: " · ")
                  + " → \(b?.language ?? "-")")
            #endif
            return text
        }
        analyzerCancel = { for s in sessions + quick { s.cancel() } }
        // Mikrofon zuerst starten: Puffer landen im Stream, bis der Analyzer sie abholt.
        // `start` darf nicht vorher abgewartet werden – es kann auf die erste Eingabe warten.
        let feeders = (sessions + quick).map(\.feeder)
        do {
            try startEngine { buffer in for f in feeders { f.append(buffer) } }
        } catch {
            analyzerFinish = nil
            analyzerCancel = nil
            analyzerFlush = nil
            for s in sessions + quick { s.cancel() }
            teardown()
            throw error
        }
        #if DEBUG
        print("[OSKAR.Sprache] SpeechAnalyzer aktiv"); fflush(stdout)
        #endif
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            watchTurn()
            for s in sessions + quick { s.start() }
        }
    }

    private func withoutWakeWord(_ text: String) -> String {
        afterWakeWord ? WakeWord.command(in: text) ?? "" : text
    }

    private func startEngine(_ recognize: @escaping (AVAudioPCMBuffer) -> Void) throws {
        // Warten auf „Hey Oskar“ endet hier; der schon gehörte Anfang des Satzes kommt vor dem ersten neuen Ton
        let early = WakeWord.shared.handOver()
        let timeline = gate?.timeline, clock = clock
        let sink: (AVAudioPCMBuffer) -> Void = { buffer in
            recognize(buffer)
            timeline?.append(buffer)
        }
        if afterWakeWord { early.forEach { sink($0); TurnAudio.shared.append($0) } }
        // Gesprächsmodus mit Echounterdrückung: an der gemeinsamen Engine hören, damit OSKARs Stimme herausgerechnet wird
        if AudioHub.shared.voiceProcessing {
            let hub = AudioHub.shared
            let input = hub.engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                clock.append(buffer)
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
            clock.append(buffer)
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
        watcher?.cancel()
        task?.cancel()
        gate?.onChange = nil
        gate = nil
        analyzerCancel?()
        analyzerCancel = nil
        analyzerFinish = nil
        analyzerFlush = nil
        teardown()
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    /// Neuer Text der Erkennung: merken, Takt messen, Turn-Ende neu bewerten.
    private func heard(_ text: String) {
        if afterWakeWord, text.isEmpty { return }   // erst die Anrede – weiter auf die Frage warten
        let changed = text != transcript
        transcript = text
        onPartial?(text)
        guard changed else { return }
        textAt = Date()
        resumedAfterText = nil
        if !flushing, !pause.settled { lateTextAt = textAt }
        if utteranceStart == nil, !text.isEmpty {
            utteranceStart = clock.firstVoice ?? began
            ClaudeClient.preconnect()   // TLS steht, bevor die Frage fertig ist
            if !bargeIn { SwarmSignal.shared.gesture(.perk) }   // jemand spricht – aufmerken
            #if os(macOS)
            CloneVoiceServer.shared.warmIfIdle()   // Stimme ins RAM holen, solange noch gesprochen wird
            #endif
        }
        if !bargeIn { Listener.heard(text) }
        TurnTiming.userSpoke(text, began: utteranceStart ?? began)
    }

    // MARK: Satzende

    /// Prüft laufend, ob ausgeredet ist – ohne ein Wort nach 8 s aufgeben (beim Dazwischenreden beendet der Aufrufer).
    private func watchTurn() {
        began = Date()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
                guard let self, !Task.isCancelled, self.continuation != nil else { return }
                self.checkTurn()
            }
        }
    }

    private func checkTurn() {
        let now = Date()
        let gaps = clock.takeGaps()
        if !bargeIn, !transcript.isEmpty { gaps.forEach(TurnTiming.notePause) }
        if transcript.isEmpty, !bargeIn {
            let waited = now.timeIntervalSince(began)
            let speaking = clock.lastVoice.map { now.timeIntervalSince($0) < 1.5 } ?? false
            // Hört man gerade eine Stimme, kommt der Text noch; Dauerlärm hält das Mikrofon aber nicht ewig offen
            if waited > (speaking ? 14 : 8) { complete(nil); return }
        }
        // Nach „Hey Oskar“ kann die ganze Frage schon vor dem ersten neuen Ton gefallen sein
        guard var from = clock.lastVoice ?? (afterWakeWord || !transcript.isEmpty ? began : nil) else { return }
        if !transcript.isEmpty {
            // Musik oder Lärm: Es wird nie still – dann zählt, dass kein Text mehr dazukommt
            // (ab dem ersten Neueinsatz nach dem letzten Text; jeder weitere könnte ein Taktschlag sein)
            if resumedAfterText == nil, let r = clock.resumed, r > textAt { resumedAfterText = r }
            from = min(from, (resumedAfterText ?? textAt).addingTimeInterval(1.8))
            // Sehr leise gesprochen: Der Text (bis 1 s später) verrät, dass doch noch etwas kam
            from = max(from, lateTextAt.addingTimeInterval(-1))
        }
        if abs(from.timeIntervalSince(pause.from)) > 0.01 { pause = Pause(from: from) }
        let quiet = now.timeIntervalSince(from)

        if !bargeIn, SmartTurn.shared.available, pause.judged < TurnEnd.judgeAt.count, quiet >= TurnEnd.judgeAt[pause.judged] {
            pause.judged += 1
            Task {
                guard let p = await SmartTurn.shared.probability(), self.pause.from == from else { return }
                self.pause.melody.append(p)
            }
        }
        if !pause.flushed, quiet >= TurnEnd.flushAfter {
            pause.flushed = true
            Task {
                self.flushing = true
                if let flush = self.analyzerFlush { await flush() } else { try? await Task.sleep(for: .milliseconds(150)) }
                self.flushing = false
                if self.pause.from == from { self.pause.settled = true }
            }
        }
        guard !transcript.isEmpty, pause.settled || quiet > 1.5 else { return }

        let text = transcript, shape = Self.utteranceShape(text)
        if shape == .complete, likelyFor != text { likelyFor = text; onLikelyComplete?(text) }
        var need = TurnEnd.need(shape, melody: pause.score, base: silenceBase, thinking: TurnTiming.typicalPause)
        let spoken = utteranceStart.map { now.timeIntervalSince($0) } ?? 0
        // Langer Monolog und Satz fertig → OSKAR darf übernehmen (wie ein Gesprächspartner, der einhakt)
        endedByTakeover = shape == .complete && takeoverAfter.map { spoken > $0 } ?? false
        if endedByTakeover { need = min(need, 0.45) }
        #if os(macOS)
        // Mund bewegt sich noch → nicht fertig, egal was die Stille sagt
        if Prefs.lipTurnCue, MouthWatch.shared.mouthMoving == true { need = max(need, 0.9) }
        #endif
        if quiet >= need {
            #if DEBUG
            print(String(format: "[OSKAR.Satzende] still %.2f s, Tonfall %.2f, \(shape) „\(text.suffix(40))“", quiet, pause.score ?? -1)); fflush(stdout)
            #endif
            complete(nil)
        } else if shape != .complete, !bargeIn {
            duringPause(text, quiet: quiet, spoken: spoken)
        }
    }

    /// Denkpause mitten im Satz: nicken, „mhm“ oder das gesuchte Wort anbieten – jedes höchstens einmal je Pause.
    private func duringPause(_ text: String, quiet: Double, spoken: Double) {
        // Sichtbar nicken – häufiger und früher als das hörbare „mhm“
        if !pause.nodded, quiet > 0.4, spoken > 2.5, Date().timeIntervalSince(lastNod) > nodSpacing {
            pause.nodded = true
            lastNod = Date()
            nodSpacing = .random(in: 3.5...6)
            SwarmSignal.shared.gesture(.nod)
        }
        if !pause.hummed, let hum = onBackchannelMoment, quiet > 0.5, spoken > 7, Date().timeIntervalSince(lastBackchannel) > 9 {
            pause.hummed = true
            lastBackchannel = Date()
            hum()
        }
        // Wort auf der Zunge: einmal je Stelle anbieten
        if !pause.searched, let search = onWordSearch, quiet > 0.7, wordSearchFor != text, Humanity.isSearchingWord(text) {
            pause.searched = true
            wordSearchFor = text
            search(text)
        }
    }

    /// `unsure`: endet auf ein Wort, nach dem oft noch etwas kommt, das den Satz aber auch schließen kann („Mach das Licht an“).
    enum UtteranceShape: Equatable { case complete, open, unsure, incomplete }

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
        // Davon können diese einen Satz auch beenden: „Mach das Licht an“, „Wie spät ist das“, „Was kannst du“
        let closing: Set<String> = [
            "an", "aus", "auf", "ab", "ein", "zu", "vor", "nach", "mit", "um", "durch", "bei", "über", "unter", "in", "on", "to", "for", "with", "at", "from",
            "das", "die", "keine", "keinen", "also",
            "ich", "du", "er", "wir", "man", "mir", "mich", "dir", "dich", "uns", "ihr", "i", "we", "that",
            "ist", "sind", "bin", "bist", "war", "hat", "habe", "haben", "hast", "wird", "werde", "kann", "könnte", "soll", "sollte", "will", "möchte", "würde", "muss", "müsste", "darf",
            "is", "are", "was", "would", "could", "should", "can",
            "so", "noch", "mal", "etwas", "irgendwie", "sehr", "much", "like", "daran", "darauf", "darüber", "davon", "dafür",
        ]
        if hesitation.contains(last) { return .incomplete }
        if TurnEnd.awaitsVerb(t) { return .incomplete }
        if closing.contains(last), words.count > 1 { return .unsure }
        if continuing.contains(last) { return .incomplete }
        if t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!") { return .complete }
        // Kurze Antworten und typische Satzenden sind fertig
        let closers: Set<String> = ["ja", "nein", "nee", "okay", "ok", "genau", "danke", "bitte", "stimmt", "richtig", "klar", "gut", "super", "stopp", "stop", "tschüss",
                                    "yes", "no", "yeah", "thanks", "please", "right", "sure", "fine"]
        if closers.contains(last) || words.count <= 2 { return .complete }
        return .open
    }

    private func complete(_ error: Error?) {
        guard let cont = continuation else { return }
        continuation = nil
        gate?.onChange = nil
        watcher?.cancel()
        if error == nil, !transcript.isEmpty, !bargeIn {
            TurnTiming.turnEnded(speechEnd: clock.lastVoice ?? Date())
            // Kurz nach dem Ende der Frage Luft holen – tiefer, wenn eine längere Antwort zu erwarten ist
            SwarmSignal.shared.gesture(.inhale(Listener.breathDepth(for: transcript)))
        }
        request?.endAudio()
        task?.finish()
        let finish = analyzerFinish
        analyzerFinish = nil
        analyzerCancel = nil
        analyzerFlush = nil
        teardown()
        if let error { cont.resume(throwing: error); return }
        guard let finish else { cont.resume(returning: transcript); return }
        // Analyzer: Mikrofon ist schon aus, jetzt noch das endgültige Ergebnis abholen (max. ~1 s).
        let soFar = transcript
        Task { @MainActor in
            let final = await finish()
            // Vorläufig durchgelassen, am Ende aber doch eine fremde Stimme → nichts gehört
            cont.resume(returning: final.isEmpty && !self.ignoredOthers ? soFar : final)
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
