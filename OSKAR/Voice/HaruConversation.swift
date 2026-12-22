#if os(macOS)
import AVFoundation
import Foundation

/// Gesprächsmodus mit Haru: Full-Duplex-Sprachmodell, das gleichzeitig zuhört und spricht (lokal, über HaruServer).
///
/// Haru kennt keine Werkzeuge – es plaudert nur. Parallel läuft die lokale Spracherkennung auf demselben Mikrofon:
/// Sie schreibt mit, erkennt Schlussworte („Danke, das war's“) und Aufträge an OSKAR („Oskar, stell einen Timer …“),
/// die dann an den normalen Assistenten gehen. AppModel verdrahtet die Callbacks.
@MainActor
@Observable
final class HaruConversation {
    static let shared = HaruConversation()

    enum State: Equatable {
        case off
        case startingServer(String)
        case connecting
        case running
        case failed(String)
    }

    enum EndReason: Equatable {
        /// Von außen beendet (Knopf, stopConversation).
        case stopped
        /// Schlusswort des Nutzers.
        case userEnded(String)
        /// Zu lange nichts vom Nutzer.
        case silence
        /// Auftrag für den normalen Assistenten (kam vorher schon über onCommand).
        case command(String)
        case failed(String)

        /// Hinweis für den Chat (nil = nichts anzeigen).
        var message: String? {
            switch self {
            case .silence: "Gespräch mit Haru beendet – eine Weile nichts gehört."
            case .failed(let m): "Haru: \(m)"
            default: nil
            }
        }
    }

    private enum Stage: Equatable { case off, starting, connecting, running, failed(String) }
    private var stage: Stage = .off

    var state: State {
        switch stage {
        case .off: .off
        case .starting:
            if case .starting(let s) = HaruServer.shared.phase { .startingServer(s) } else { .startingServer("Haru startet …") }
        case .connecting: .connecting
        case .running: .running
        case .failed(let m): .failed(m)
        }
    }

    var isActive: Bool { [.starting, .connecting, .running].contains(stage) }

    /// Kurztext für Statuszeile/Pille.
    var statusText: String {
        switch state {
        case .off: ""
        case .startingServer(let s): s
        case .connecting: "Verbinde mit Haru …"
        case .running: haruSpeaking ? "Haru spricht" : "Gespräch mit Haru"
        case .failed(let m): "Haru: \(m)"
        }
    }

    /// Was der Nutzer gerade sagt (laufende Erkennung).
    private(set) var liveUser = ""
    /// Was Haru gerade sagt (laufende Runde).
    private(set) var liveOskar = ""
    private(set) var haruSpeaking = false

    // MARK: Callbacks (Hauptthread)

    /// Erkannte Äußerung des Nutzers (fertiger Abschnitt).
    var onUser: ((String) -> Void)?
    /// Harus Worte einer Runde, wenn sie zu Ende ist.
    var onOskar: ((String) -> Void)?
    /// Auftrag an den normalen Assistenten – die Haru-Sitzung endet direkt danach.
    var onCommand: ((String) -> Void)?
    /// Hybrid (Prefs.haruHybrid + OSKAR-Patch am Server): Auftrag im Hintergrund erledigen, das Gespräch läuft weiter.
    /// Liefert den Text, den Haru danach sagen soll (nil = nichts sagen).
    var onBackgroundTask: ((String) async -> String?)?
    /// Nutzer spricht (höchstens einmal pro Sekunde) – z. B. für die Anwesenheit. Nur echte Nutzerstimme:
    /// Teilergebnisse, die Harus eigenes Restecho sein können, zählen erst nach dem Echo-Abgleich am Abschnittsende.
    var onUserSpeech: (() -> Void)?
    /// Laufende Erkennung (für die Zwischenanzeige).
    var onPartial: ((String) -> Void)?
    /// Sitzung vorbei (auch nach Fehlern) – genau einmal pro Start.
    var onEnded: ((EndReason) -> Void)?

    // MARK: Intern

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var client: HaruClient?
    @ObservationIgnored private var audio: HaruAudio?
    @ObservationIgnored private var transcriber: HaruTranscriber?
    @ObservationIgnored private var control: Task<Void, Never>?
    @ObservationIgnored private var usesServer = false
    @ObservationIgnored private var ducked = false
    @ObservationIgnored private var language = "de"
    @ObservationIgnored private var reference: String?
    @ObservationIgnored private var retriedWithoutVoice = false
    @ObservationIgnored private var helloSeen = false
    @ObservationIgnored private var frameSamples = 6400
    @ObservationIgnored private var stepMs: Double = 100
    @ObservationIgnored private var lastFrameAt = Date()
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var lastUserSpeech = Date()
    @ObservationIgnored private var lastSpeechCallback = Date.distantPast
    @ObservationIgnored private var segment = ""
    @ObservationIgnored private var segmentChangedAt = Date()
    @ObservationIgnored private var segmentHadHaru = false
    @ObservationIgnored private var turn = ""
    @ObservationIgnored private var lastTextAt = Date()
    @ObservationIgnored private var recentHaru = ""
    @ObservationIgnored private var lastHaruAudible = Date.distantPast
    @ObservationIgnored private var micLevel: Float = 0
    @ObservationIgnored private var noiseFloor: Float = -60
    @ObservationIgnored private var peak: Float = -35
    @ObservationIgnored private static var loggedAssets = false
    /// Server kann Text einspeisen (OSKAR-Patch) → Hybrid möglich.
    @ObservationIgnored private var supportsInject = false
    /// Zuletzt eingespeister Text – Harus Wiedergabe davon steht schon als OSKARs Antwort im Chat.
    @ObservationIgnored private var injected = ""
    /// Aufträge, die gerade im Hintergrund laufen.
    @ObservationIgnored private(set) var backgroundTasks = 0

    private init() {}

    // MARK: Start / Stopp

    /// Startet eine Sitzung (Server bei Bedarf hochfahren, verbinden, Audio an). Kehrt sofort zurück.
    func start() {
        guard !isActive else { return }
        generation += 1
        let gen = generation
        stage = .starting
        liveUser = ""; liveOskar = ""; haruSpeaking = false
        segment = ""; turn = ""; recentHaru = ""
        helloSeen = false; retriedWithoutVoice = false; frames = 0
        runTask = Task { await run(gen) }
    }

    /// Von außen beenden (Knopf, Gesprächsmodus aus). Ruft onEnded(.stopped).
    func stop() { end(.stopped) }

    private func run(_ gen: Int) async {
        do {
            guard await SpeechInput.requestPermissions() else { throw HaruError("Mikrofon- oder Spracherkennungszugriff fehlt.") }
            guard gen == generation else { return }
            language = HaruPersona.preferredLanguage()
            HaruServer.shared.beginUse(); usesServer = true
            MusicDucker.shared.duck(); ducked = true
            SwarmSignal.shared.mode = .thinking
            // Stimmprobe parallel zum Serverstart vorbereiten
            let lang = language
            let voiceTask = Task { await HaruVoice.referencePath(language: lang) }
            try await HaruServer.shared.ensureRunning(language: language)
            guard gen == generation else { return }
            stage = .connecting
            reference = await voiceTask.value
            guard gen == generation else { return }
            try await connect(gen)
        } catch {
            guard gen == generation else { return }
            end(.failed(error.localizedDescription))
        }
    }

    /// Verbinden (der Server nimmt nur einen Client gleichzeitig – kurz nach einem Gespräch evtl. noch belegt).
    private func connect(_ gen: Int) async throws {
        let path = HaruServer.socketPath
        var lastError: Error?
        var c: HaruClient?
        for attempt in 0..<8 {
            do { c = try await Task.detached { try HaruClient(path: path) }.value; break } catch { lastError = error }
            try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            guard gen == generation else { return }
        }
        guard let c else { throw lastError ?? HaruError("Keine Verbindung zum Haru-Server.") }
        guard gen == generation else { c.close(); return }
        client = c
        helloSeen = false

        // Audio sofort an (Echounterdrückung braucht einen Moment), Mikrofon geht aber erst ab HELLO an den Server
        if audio == nil {
            let a = HaruAudio()
            let t = HaruTranscriber()
            a.onMic = Self.micHandler(forward: forward, transcriber: t) { [weak self] db in self?.feedMic(db) }
            a.onFailure = { [weak self] m in self?.end(.failed(m)) }
            do { try a.start() } catch { a.stop(); throw error }
            audio = a
            transcriber = t
            t.onText = { [weak self] in self?.heard($0) }
            t.onFinal = { [weak self] in self?.commitSegment() }
            Task { await t.start(language: Prefs.language) }
        }

        let forward = forward
        c.startReading { [weak self, weak a = audio] event in
            // Zeitkritisches direkt auf dem Lese-Thread, nicht über den Hauptthread:
            // HELLO → Wiedergabe vorbereiten und Mikrofon freigeben (Frame 0 folgt sofort), Frames → Wiedergabepuffer
            switch event {
            case .hello(_, _, let step):
                if let a {
                    a.playback.reset(lead: Self.leadSamples(stepMs: step, micChunk: a.micChunkSeconds),
                                     tolerance: Int(0.12 * HaruAudio.sampleRate))
                }
                forward.client = c
            case .frame(_, _, let pcm):
                a?.playback.push(pcm)
            default:
                break
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, gen: gen, from: c) } }
        }
    }

    /// Vorlauf: Modellschritt + größter Mikrofonblock + Reserve – dann schließt Frame k+1 lückenlos an Frame k an.
    nonisolated private static func leadSamples(stepMs: Double, micChunk: Double) -> Int {
        let step = stepMs > 0 ? stepMs / 1000 : 0.1
        return Int((step + max(0.01, micChunk) + 0.06) * HaruAudio.sampleRate)
    }

    /// Wohin das Mikrofon geht – vom Tap-Thread gelesen, ab HELLO gesetzt.
    @ObservationIgnored private let forward = HaruMicForward()

    /// Läuft auf dem Tap-Thread: an Haru und die Spracherkennung, Pegel auf den Hauptthread.
    nonisolated private static func micHandler(forward: HaruMicForward, transcriber: HaruTranscriber,
                                               level: @escaping @MainActor (Float) -> Void) -> ([Float], AVAudioPCMBuffer) -> Void {
        { [weak transcriber] samples, buffer in
            transcriber?.append(buffer)
            forward.client?.sendAudio(samples)
            let db = decibels(samples)
            DispatchQueue.main.async { MainActor.assumeIsolated { level(db) } }
        }
    }

    private func handle(_ event: HaruClient.Event, gen: Int, from c: HaruClient) {
        guard gen == generation, c === client else { return }
        switch event {
        case .assets(let assets):
            if !Self.loggedAssets {
                Self.loggedAssets = true
                let langs = (assets["languages"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String }
                SpotifyService.log("Haru-ASSETS: Schlüssel \(assets.keys.sorted().joined(separator: ", ")) · Sprachen \(langs.joined(separator: ", ")) · Stimmen \((assets["voices"] as? [String: Any])?.keys.sorted().joined(separator: ", ") ?? "–") · \(assets["precision"] ?? "?")")
            }
            supportsInject = (assets["features"] as? [String] ?? []).contains("inject")
            let lang = HaruPersona.language(in: assets, preferred: language)
            var request = HaruPersona.request(assets: assets, language: lang)
            request["guidance_scale"] = Prefs.haruGuidance
            request["speak_first"] = Prefs.haruSpeakFirst
            if let reference, !retriedWithoutVoice { request["reference_path"] = reference }
            SpotifyService.log("Haru: START (\(lang), Guidance \(String(format: "%.1f", Prefs.haruGuidance)), Stimme \(request["reference_path"] as? String ?? "Standard"))")
            c.sendJSON(.start, request)

        case .hello(_, let frameSamples, let stepMs):
            helloSeen = true
            self.frameSamples = frameSamples
            if stepMs > 0 { self.stepMs = stepMs }
            // Wiedergabe und Mikrofon hat schon der Lese-Thread vorbereitet
            let lead = Self.leadSamples(stepMs: stepMs, micChunk: audio?.micChunkSeconds ?? 0)
            stage = .running
            lastUserSpeech = Date()
            lastFrameAt = Date()
            SpotifyService.log("Haru: Gespräch läuft (Schritt \(Int(self.stepMs)) ms, Vorlauf \(lead * 1000 / Int(HaruAudio.sampleRate)) ms, Echounterdrückung \(audio?.voiceProcessing == true ? "an" : "aus"))")
            startControl(gen)

        case .frame:
            frames += 1
            lastFrameAt = Date()

        case .text(let t):
            turn += t
            lastTextAt = Date()
            liveOskar = turn.trimmingCharacters(in: .whitespacesAndNewlines)

        case .ready:
            break

        case .error(let message):
            SpotifyService.log("Haru-Fehler: \(message)")
            // Stimmprobe abgelehnt (zu kurz, nicht lesbar)? Einmal ohne versuchen
            if !helloSeen, reference != nil, !retriedWithoutVoice {
                retriedWithoutVoice = true
                forward.client = nil
                c.close()
                client = nil
                Task { do { try await connect(gen) } catch { end(.failed(error.localizedDescription)) } }
                return
            }
            end(.failed(message))

        case .closed:
            // Eigener Abbau oder Wiederholung ohne Stimme – nichts tun
            guard client === c else { return }
            end(.failed(helloSeen ? "Verbindung zu Haru unterbrochen." : "Der Haru-Server hat die Verbindung abgelehnt (läuft noch ein anderes Gespräch?)."))
        }
    }

    // MARK: Laufende Steuerung

    private func startControl(_ gen: Int) {
        control?.cancel()
        control = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, gen == self.generation, self.stage == .running else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let now = Date()
        let out = audio?.playback.level ?? 0
        let audible = out > 0.01
        if audible { lastHaruAudible = now }
        if haruSpeaking != audible { haruSpeaking = audible }
        if audible && !segment.isEmpty { segmentHadHaru = true }

        // Schwarm: Harus Stimme oder Mikrofon
        let swarm = SwarmSignal.shared
        if audible {
            swarm.mode = .speaking
            swarm.level = max(swarm.level, min(1, out * 5))
        } else {
            swarm.mode = .listening
            swarm.level = max(swarm.level, micLevel)
        }

        // Harus Runde zu Ende: eine Weile keine neuen Worte
        if !turn.isEmpty, now.timeIntervalSince(lastTextAt) > 0.9 { publishTurn() }

        // Äußerung des Nutzers zu Ende?
        if !segment.isEmpty {
            let shape = SpeechInput.utteranceShape(segment)
            let wait: Double = shape == .complete ? 0.8 : shape == .open ? 1.1 : 2.0
            if now.timeIntervalSince(segmentChangedAt) > wait { commitSegment() }
        }

        // Ohne Spracherkennung zählt der Mikrofonpegel als „Nutzer spricht“ – nicht im Nachhall von Harus Stimme
        if transcriber?.available != true, micLevel > 0.45, !audible, now.timeIntervalSince(lastHaruAudible) > Self.echoTail {
            userSpoke(genuine: true)
        }

        // Lange nichts vom Nutzer → Ende (nicht mitten in Harus Satz)
        if now.timeIntervalSince(lastUserSpeech) > Prefs.haruSilenceTimeout, !audible, turn.isEmpty, segment.isEmpty {
            end(.silence)
            return
        }
        // Keine Frames mehr: Modell hat das Gespräch beendet oder hängt
        if now.timeIntervalSince(lastFrameAt) > 5 {
            end(.failed(frames > 0 ? "Haru sendet nichts mehr – Gespräch beendet." : "Haru antwortet nicht."))
        }
    }

    private func publishTurn() {
        let text = turn.trimmingCharacters(in: .whitespacesAndNewlines)
        turn = ""
        liveOskar = ""
        guard !text.isEmpty else { return }
        recentHaru = String((recentHaru + " " + text).suffix(600))
        // Bloße Rückmeldungen („mhm“, „ja“) nicht in den Chat
        if Self.isBackchannel(text) { return }
        // Haru hat ein eingespeistes Ergebnis gesagt – das steht schon als OSKARs Antwort im Chat
        if !injected.isEmpty, Self.overlap(text, injected) > 0.6 { injected = ""; return }
        onOskar?(text)
    }

    // MARK: Spracherkennung

    private func heard(_ text: String) {
        guard stage == .running || stage == .connecting else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != segment else { return }
        if segment.isEmpty { segmentHadHaru = Date().timeIntervalSince(lastHaruAudible) < 0.5 }
        segment = t
        segmentChangedAt = Date()
        guard !t.isEmpty else { return }
        liveUser = t
        onPartial?(t)
        // Teilergebnis ohne Haru in der Nähe ist sicher der Nutzer; sonst kann es Harus Restecho sein –
        // dann zählt es nur fürs Stille-Zeitlimit, die Anwesenheit erst nach dem Echo-Abgleich in commitSegment
        userSpoke(genuine: !segmentHadHaru && Date().timeIntervalSince(lastHaruAudible) > Self.echoTail)
    }

    /// So lange nach Harus letztem hörbarem Ton kann Erkanntes noch Restecho sein.
    private static let echoTail: TimeInterval = 0.5

    /// Nutzer spricht: Stille-Zeitlimit zurücksetzen. `genuine`: sicher die Stimme des Nutzers (nicht Harus Echo) –
    /// nur dann geht es an `onUserSpeech` (Anwesenheit), höchstens einmal pro Sekunde.
    private func userSpoke(genuine: Bool) {
        lastUserSpeech = Date()
        guard genuine else { return }
        if Date().timeIntervalSince(lastSpeechCallback) > 1 {
            lastSpeechCallback = Date()
            onUserSpeech?()
        }
    }

    private func commitSegment() {
        var text = segment
        segment = ""
        liveUser = ""
        // Nur nach einem echten Abschnitt neu ansetzen – ein leerer (z. B. Erkenner-Ende ohne Text) braucht keinen Schnitt
        if !text.isEmpty { transcriber?.cut() }
        guard stage == .running else { return }
        // Restecho von Haru (trotz Echounterdrückung) vorne abschneiden
        if segmentHadHaru, !recentHaru.isEmpty || !turn.isEmpty {
            text = AppModel.stripEcho(text, spoken: recentHaru + " " + turn)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Nach dem Echo-Abgleich bleibt echte Nutzerstimme übrig – jetzt auch für die Anwesenheit
        userSpoke(genuine: true)
        // Klingelt ein Wecker, gilt „Stopp“ ihm und beendet nicht das Gespräch
        if let r = MacAlarms.shared.handle(text) {
            onUser?(text)
            onOskar?(r.reply)
            return
        }
        // Auftrag an OSKAR: kein onUser – der normale Assistent schreibt den Auftrag selbst in den Chat
        let hybrid = Prefs.haruHybrid && supportsInject && onBackgroundTask != nil
        if let task = Self.command(in: text) ?? (hybrid ? Self.implicitCommand(in: text) : nil) {
            SpotifyService.log("Haru: Auftrag an OSKAR – \(task)\(hybrid ? " (im Hintergrund)" : "")")
            publishTurn()
            if hybrid, let run = onBackgroundTask {
                runInBackground(task, run)
                return
            }
            let gen = generation
            onCommand?(task)
            if gen == generation { end(.command(task)) }
            return
        }
        onUser?(text)
        if AppModel.endsConversation(text) { end(.userEnded(text)) }
    }

    // MARK: Hybrid

    /// Auftrag im Hintergrund erledigen; das Ergebnis sagt Haru, sobald der Nutzer gerade nicht spricht.
    private func runInBackground(_ task: String, _ run: @escaping (String) async -> String?) {
        let gen = generation
        backgroundTasks += 1
        Task { @MainActor [weak self] in
            let answer = await run(task)
            guard let self else { return }
            self.backgroundTasks -= 1
            guard gen == self.generation, self.stage == .running,
                  let answer = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else { return }
            await self.inject(answer, gen: gen)
        }
    }

    /// Wartet kurz, bis der Nutzer eine Pause macht (höchstens 6 s), und gibt Haru den Text.
    private func inject(_ text: String, gen: Int) async {
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            guard gen == generation, stage == .running else { return }
            if segment.isEmpty, Date().timeIntervalSince(lastUserSpeech) > 0.5 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard gen == generation, stage == .running, let client else { return }
        injected = text
        lastUserSpeech = Date()   // Antwort läuft – Stille-Zeitlimit neu beginnen
        client.sendJSON(.inject, ["text": text])
        SpotifyService.log("Haru: Ergebnis eingespeist (\(text.count) Zeichen)")
    }

    /// Anteil der Wörter von `a`, die auch in `b` vorkommen.
    static func overlap(_ a: String, _ b: String) -> Double {
        func words(_ s: String) -> [String] { s.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 1 } }
        let wa = words(a), wb = Set(words(b))
        guard !wa.isEmpty else { return 0 }
        return Double(wa.filter(wb.contains).count) / Double(wa.count)
    }

    // MARK: Ende

    private func end(_ reason: EndReason) {
        guard stage != .off, !isFailed else { return }
        generation += 1
        runTask?.cancel(); runTask = nil
        control?.cancel(); control = nil
        forward.client = nil
        if !turn.isEmpty, reason != .stopped { publishTurn() }
        turn = ""
        transcriber?.stop(); transcriber = nil
        audio?.stop(); audio = nil
        client?.close(); client = nil
        if ducked { MusicDucker.shared.release(); ducked = false }
        if usesServer { HaruServer.shared.endUse(); usesServer = false }
        SwarmSignal.shared.mode = .idle
        SwarmSignal.shared.level = 0
        liveUser = ""; liveOskar = ""; haruSpeaking = false
        segment = ""
        if case .failed(let m) = reason { stage = .failed(m) } else { stage = .off }
        SpotifyService.log("Haru: Gespräch beendet (\(reason))")
        onEnded?(reason)
    }

    private var isFailed: Bool { if case .failed = stage { true } else { false } }

    // MARK: Pegel

    private func feedMic(_ db: Float) {
        // Wie SpeechInput: Grundrauschen und Spitzen mitführen, damit der Schwarm überall gleich reagiert
        noiseFloor = db < noiseFloor ? db : noiseFloor + (db - noiseFloor) * 0.003
        peak = max(db, peak - 0.08)
        let range = max(14, peak - noiseFloor)
        micLevel = max(0, min(1, (db - noiseFloor - 4) / range))
    }

    nonisolated private static func decibels(_ s: [Float]) -> Float {
        guard !s.isEmpty else { return -100 }
        var sum: Float = 0
        for x in s { sum += x * x }
        return 20 * log10(sqrt(sum / Float(s.count)) + 1e-7)
    }

    // MARK: Erkennung von Aufträgen

    /// „Oskar, stell einen Timer auf zehn Minuten“ oder „Frag Oskar, wie das Wetter wird“ → der Auftrag.
    /// Bloßes Plaudern mit Oskar („Oskar, wie geht's dir?“) bleibt bei Haru – Haru heißt ja selbst Oskar.
    static func command(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let ask = #"^(?:ähm?\s+|also\s+|okay\s+|ok\s+)?(?:frag|frage|ask)\s+(?:mal\s+)?(?:den\s+)?(?:richtigen\s+|echten\s+)?os[ck]ar\b[\s,:]*"#
        let addressed = #"^(?:hey\s+|hallo\s+|he\s+|ok\s+|okay\s+)?os[ck]ar\b[\s,:!]*"#
        let isAsk: Bool
        let range: Range<String.Index>
        if let r = lower.range(of: ask, options: .regularExpression) { isAsk = true; range = r }
        else if let r = lower.range(of: addressed, options: .regularExpression) { isAsk = false; range = r }
        else { return nil }
        var rest = String(t[range.upperBound...]).trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        let words = rest.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= 3 else { return nil }
        guard isAsk || looksLikeTask(rest.lowercased()) else { return nil }
        rest = rest.prefix(1).uppercased() + rest.dropFirst()
        return rest
    }

    /// Hybrid: Auftrag auch ohne „Oskar, …“ – aber nur bei klarer Aufforderung am Satzanfang
    /// („Stell einen Timer auf zehn Minuten“, „Wie wird das Wetter morgen?“), nicht bei bloßer Erwähnung („ich hab Musik gehört“).
    static func implicitCommand(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var lower = t.lowercased()
        for lead in ["ähm ", "äh ", "also ", "okay ", "ok ", "und ", "dann "] where lower.hasPrefix(lead) { lower.removeFirst(lead.count) }
        guard lower.split(whereSeparator: { $0.isWhitespace }).count >= 3 else { return nil }
        let imperative = ["spiel ", "spiele ", "öffne ", "schreib ", "schreibe ", "schick ", "schicke ", "sende ", "erinner ", "erinnere ",
                          "stell ", "stelle ", "setz ", "setze ", "such ", "suche ", "zeig ", "zeige ", "starte ", "stopp ", "stoppe ", "pausier",
                          "lies ", "trag ", "schalte ", "dreh ", "weck ", "wecke ", "notier", "merk dir", "ruf ", "mach die musik", "mach musik",
                          "wie wird das wetter", "wie ist das wetter", "wie spät", "was steht", "wann ist mein", "hab ich heute", "habe ich heute",
                          "hab ich morgen", "habe ich morgen", "kannst du mir", "könntest du mir", "schau mal nach", "schau nach",
                          "play ", "open ", "set a", "set an", "remind ", "send ", "search ", "show me", "start ", "stop ", "pause ", "read ",
                          "turn ", "call ", "what's the weather", "what time", "do i have", "can you check", "look up"]
        guard imperative.contains(where: { lower.hasPrefix($0) }) else { return nil }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// Klingt das nach einem Auftrag (Werkzeug, Nachschlagen) statt nach Plaudern?
    static func looksLikeTask(_ t: String) -> Bool {
        let starts = ["spiel", "spiele", "mach", "mache", "öffne", "schreib", "schreibe", "schick", "schicke", "sende", "erinner", "erinnere",
                      "stell", "stelle", "setz", "setze", "such", "suche", "zeig", "zeige", "starte", "start", "stopp", "stoppe", "pausier",
                      "lies", "trag", "schalte", "dreh", "wecke", "weck", "notier", "notiere", "merk", "merke", "ruf", "plane", "buch",
                      "kannst du", "könntest du", "würdest du", "bitte", "wie wird", "wie ist das wetter", "wie spät", "was steht", "wann ist",
                      "play", "open", "set", "remind", "send", "search", "show", "start", "stop", "pause", "read", "turn", "call", "find",
                      "can you", "could you", "please", "what's the weather", "what time"]
        if starts.contains(where: { t.hasPrefix($0 + " ") || t == $0 }) { return true }
        let keywords = ["timer", "wecker", "alarm", "termin", "kalender", "erinnerung", "nachricht", "whatsapp", "mail", "e-mail", "spotify",
                        "musik", "song", "playlist", "lauter", "leiser", "wetter", "nachrichten", "briefing", "google", "internet", "webseite",
                        "datei", "ordner", "app", "notiz", "einkaufsliste", "licht", "calendar", "reminder", "message", "music", "weather", "file"]
        return keywords.contains { t.contains($0) }
    }

    static func isBackchannel(_ text: String) -> Bool {
        let words = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        let set: Set<String> = ["ja", "jaja", "mhm", "hm", "hmm", "aha", "okay", "ok", "genau", "stimmt", "klar", "achso", "ah", "oh", "ach",
                                "yes", "yeah", "yep", "right", "sure", "uh", "huh", "mm", "wow"]
        return !words.isEmpty && words.count <= 2 && words.allSatisfy(set.contains)
    }
}

/// Ziel des Mikrofons, threadsicher (Tap-Thread liest, Hauptthread setzt).
final class HaruMicForward: @unchecked Sendable {
    private let lock = NSLock()
    private var c: HaruClient?
    var client: HaruClient? {
        get { lock.lock(); defer { lock.unlock() }; return c }
        set { lock.lock(); c = newValue; lock.unlock() }
    }
}
#endif
