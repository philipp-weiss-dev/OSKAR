import AVFoundation
import NaturalLanguage

/// OSKARs Stimme – Thorsten (Piper) oder die beste installierte Apple-Stimme (Premium > Erweitert > Standard).
/// Premium-Stimmen müssen einmalig geladen werden:
/// iOS: Einstellungen → Bedienungshilfen → Gesprochene Inhalte → Stimmen
/// macOS: Systemeinstellungen → Bedienungshilfen → Gesprochene Inhalte → Systemstimme → Stimmen verwalten
///
/// Alles läuft über einen lückenlosen Wiedergabeweg: Text kommt auf einmal (`speak`) oder Stück für Stück, während das
/// Modell noch schreibt (`beginStream` / `appendStream` / `finishStream`). Die Ausgabe holt sich jeweils alle fertigen
/// Sätze, die gerade da sind – beim Streaming beginnt sie nach dem ersten Satz, und ist das Modell schneller als die Stimme,
/// werden die Stücke von selbst länger (zusammenhängende Satzmelodie). Jedes Stück wird vorab berechnet, Stille an den
/// Rändern abgeschnitten und eine zur Satzgrenze passende Pause gesetzt.
@MainActor
final class SpeechOutput: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = SpeechOutput()

    /// Rückfall, falls eine Apple-Stimme sich nicht in Puffer rendern lässt.
    private let synth = AVSpeechSynthesizer()
    /// Rendert Apple-Stimmen in Puffer (eigene Instanz, damit Rendern und Rückfall sich nicht stören).
    private let writer = AVSpeechSynthesizer()
    private var directContinuation: CheckedContinuation<Void, Never>?

    private var engine: AVAudioEngine { AudioHub.shared.engine }
    private let player = AVAudioPlayerNode()
    private var streamStarted = Date()
    /// Nur für Selbsttests leiser stellbar.
    static var baseVolume: Float = 1
    /// Normale Lautstärke: passt sich leise an, wenn der Nutzer leise spricht (abschaltbar).
    private var normalVolume: Float {
        #if DEBUG
        if ProcessInfo.processInfo.environment["OSKAR_BOARD_TEST"] != nil { return 0 }   // Selbsttest der Tafel läuft stumm
        #endif
        return Self.baseVolume * Float(TurnTiming.volumeFactor)
    }
    private var connected = false
    /// Einheitliches Wiedergabeformat – alle Stimmen werden darauf umgerechnet, damit nie neu verkabelt werden muss.
    static let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    // MARK: Zustand der laufenden Ausgabe

    /// Gesamter bisher übergebener Text (mit Emotions-Tags).
    private var raw = ""
    /// Bis hierhin (Zeichen in `raw`) ist der Text in Stücke aufgeteilt.
    private var rawCursor: String.Index?
    private var streamFinished = true
    private var muted = false
    private var textWaiter: CheckedContinuation<Void, Never>?
    private var loop: Task<Void, Never>?
    private var token = UUID()
    /// Gefühl am Ende des zuletzt aufgeteilten Stücks (gilt fürs nächste, wenn dort kein Tag steht).
    private var carryEmotion: Emotion?
    /// Nimmt Tafel-Blöcke aus dem entstehenden Text heraus; im Text bleibt nur eine Marke.
    private var board = BoardScript.Filter()
    /// Tafel-Blöcke ohne eigenen Satz – sie gehören zum nächsten Stück.
    private var boardsAhead: [[BoardLine]] = []
    /// Das zuletzt aufgeteilte Stück endete mitten in einem unsicheren Satz – der Rest gehört noch dazu.
    private var carryUnsure = false
    /// Sprache der laufenden Ausgabe (am ersten Stück erkannt).
    private var language: String?
    /// Alles, was schon an die Stimme ging (ohne Tags) – fürs Herausfiltern des eigenen Echos.
    private var handedPlain = ""
    /// Was zuletzt gesprochen wurde (bleibt nach dem Ende stehen – für Echo-Abgleich direkt danach).
    private var lastPlain = ""

    private var scheduled = 0
    private var played = 0
    private var playbackWaiter: CheckedContinuation<Void, Never>?
    private var streamDone: CheckedContinuation<Void, Never>?
    private var soundAnnounced = false
    /// Wie viele Stücke dieser Ausgabe schon aufgeteilt wurden (das erste ist kurz).
    private var partsHanded = 0
    /// Gesetzte Pausen („[pause …]“) in dieser Antwort – mehr als die Persona erlaubt, werden normale Satzpausen.
    private var explicitPauses = 0

    /// Gespielte Stücke für „was wurde wirklich gesagt“: Text, Länge, Beginn der Wiedergabe.
    private var timeline: [(plain: String, seconds: Double, started: Date?)] = []
    private var queued: [(part: Part, buf: AVAudioPCMBuffer)] = []
    private var pulseTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    /// Satzmelodie je gerendertem Puffer (abgeholt, wenn er zu klingen beginnt).
    private var prosodyFor: [ObjectIdentifier: Prosody] = [:]
    /// Vorlauf vor der Rede (Atemzug oder Lachen) je Puffer: Dauer, und ob es ein Lachen ist.
    private var leadFor: [ObjectIdentifier: (seconds: Double, laugh: Bool)] = [:]

    /// Ein zu sprechendes Stück.
    struct Part {
        var plain: String
        var emotion: Emotion?
        /// Gefühlswechsel innerhalb des Stücks (UTF-16-Position im Stück).
        var marks: [(offset: Int, emotion: Emotion)]
        /// Kurzer Laut (Füllwort, Rückmeldung) statt Antworttext – zählt nicht als „gesagt“.
        var isClip = false
        /// Ausdrückliche Sprechpause danach („[pause 400]“) in Millisekunden – ersetzt die übliche Satzpause.
        var pauseAfter: Int? = nil
        /// Sprache dieses Stücks (BCP 47) – je Stück erkannt, damit OSKAR mitten in der Antwort wechseln kann.
        var language: String? = nil
        /// [lachen]/[schmunzeln] im Stück: davor lachen (eigene Stimme mit Clips) bzw. sichtbar lachen.
        var laugh: Laughter.Kind? = nil
        /// Erstes Stück der Antwort (für Atemzüge).
        var first = false
        /// [unsicher]/[sicher]: Stimme zögert etwas, der Schwarm zeigt es, solange der Satz klingt.
        var certainty: Certainty.Cue? = nil
        /// Was beim Sprechen an die Tafel kommt (UTF-16-Position im Stück).
        var boards: [(offset: Int, lines: [BoardLine])] = []
    }

    /// Eigene Stimme: der Anfang des ersten Stücks ist fertig, sein Rest rechnet noch. `run` spielt dann `head` und wartet auf `tail`.
    private var split: (token: UUID, head: Part, tail: Part, audio: Task<AVAudioPCMBuffer?, Never>)?

    /// Stück an einer Wortgrenze teilen, ungefähr dort, wo der Ton geteilt ist (`share`: Anteil des Anfangs).
    static func splitPart(_ part: Part, share: Double) -> (head: Part, tail: Part) {
        let text = part.plain as NSString
        let want = Int(Double(text.length) * min(0.9, max(0.1, share)))
        let space = text.range(of: " ", options: [], range: NSRange(location: want, length: text.length - want)).location
        let at = space == NSNotFound ? text.length : space
        var head = part, tail = part
        head.plain = text.substring(to: at)
        head.pauseAfter = nil
        head.marks = part.marks.filter { $0.offset < at }
        head.boards = part.boards.filter { $0.offset < at }
        tail.plain = at < text.length ? text.substring(from: at + 1) : ""
        tail.emotion = head.marks.last?.emotion ?? part.emotion
        tail.marks = part.marks.filter { $0.offset >= at }.map { (max(0, $0.offset - at - 1), $0.emotion) }
        tail.boards = part.boards.filter { $0.offset >= at }.map { (max(0, $0.offset - at - 1), $0.lines) }
        tail.laugh = nil; tail.first = false; tail.certainty = nil
        return (head, tail)
    }

    /// Sprache der zuletzt gesprochenen Antwort – der Gesprächsmodus hört danach in dieser Sprache zu.
    static var lastReplyLanguage: String?

    override init() {
        super.init()
        synth.delegate = self
        engine.attach(player)
        engine.attach(roomMix)
        engine.attach(room)
        if Self.useThorsten(for: "de-DE") { ThorstenVoice.shared.prewarm() }
    }

    /// Ist gerade etwas zu hören (oder als Rückfall-Apple-Stimme aktiv)?
    var isSpeaking: Bool { scheduled > played || synth.isSpeaking }
    /// Läuft eine Ausgabe (auch wenn gerade auf weiteren Text gewartet wird)?
    var isActive: Bool { loop != nil }
    /// Ist in der laufenden Ausgabe schon Text angekommen?
    var hasText: Bool { !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Bisher übergebener Text der laufenden Ausgabe (mit Tags).
    var streamedText: String { raw }
    /// Was OSKAR gerade sagt bzw. zuletzt gesagt hat (ohne Emotions-Tags) – zum Ausfiltern des eigenen Echos.
    var spokenText: String { handedPlain.isEmpty ? lastPlain : handedPlain }
    /// Gesprächsmodus: Audio so einrichten, dass während des Sprechens zugehört werden kann (Echounterdrückung).
    var conversationAudio = false {
        didSet {
            guard conversationAudio != oldValue else { return }
            #if os(macOS)
            // Vor dem Mikrofon anschließen: Kommt die Stimme erst an die laufende Engine, wirft das erste `play()` eine
            // Ausnahme, die macOS verschluckt – danach läuft nichts mehr auf dem Haupt-Thread
            if conversationAudio { connectIfNeeded() }
            #endif
            AudioHub.shared.setConversation(conversationAudio)
        }
    }

    /// Kennung der Thorsten-Stimme in den Einstellungen.
    static let thorstenID = "thorsten"

    /// Thorsten spricht Deutsch, wenn verfügbar und automatisch oder ausdrücklich gewählt.
    static func useThorsten(for language: String) -> Bool {
        language.hasPrefix("de") && ThorstenVoice.isAvailable
            && (Personas.activeVoiceID.isEmpty || Personas.activeVoiceID == thorstenID || Personas.activeVoiceID.hasPrefix(CloneVoice.prefix))
    }

    // MARK: Öffentliche Schnittstelle

    /// Spricht den Text und kehrt zurück, wenn er fertig gesprochen ist.
    /// Emotions-Tags wie „[freude]“ werden nicht vorgelesen, sondern steuern den Schwarm,
    /// sobald die Stimme die markierte Stelle erreicht.
    func speak(_ raw: String) async {
        beginStream()
        appendStream(raw)
        await finishStream()
    }

    /// Kennung der laufenden Ausgabe (für `endStream`).
    var currentStream: UUID { token }

    /// Kein weiterer Text mehr, ohne zu warten – nur wenn `stream` noch die laufende Ausgabe ist.
    func endStream(_ stream: UUID) {
        guard token == stream, loop != nil else { return }
        closeText()
        wakeText()
    }

    /// Neue Ausgabe beginnen; Text folgt über `appendStream`. Bricht eine laufende Ausgabe ab.
    func beginStream() {
        stop()
        token = UUID()
        raw = ""
        rawCursor = nil
        streamFinished = false
        muted = false
        carryEmotion = nil
        carryUnsure = false
        board = .init(); boardsAhead = []
        language = nil
        handedPlain = ""
        timeline = []
        soundAnnounced = false
        partsHanded = 0
        explicitPauses = 0
        player.volume = normalVolume
        streamStarted = Date()
        let t = token
        loop = Task { [weak self] in await self?.run(t) }
    }

    /// Weiterer Text (z. B. ein gestreamtes Stück der Antwort).
    func appendStream(_ delta: String) {
        guard loop != nil, !streamFinished, !delta.isEmpty else { return }
        if raw.isEmpty {
            TurnTiming.firstTokenArrived()
            // Der erste Gedanke ist da: kurzes „Aha“-Aufleuchten nach dem Nachdenken
            if SwarmSignal.shared.mode == .thinking { SwarmSignal.shared.gesture(.aha) }
        }
        raw += board.feed(delta)
        wakeText()
    }

    /// Kein Text mehr: Was der Tafel-Filter noch zurückhält, freigeben.
    private func closeText() {
        guard !streamFinished else { return }
        raw += board.feed("", last: true)
        streamFinished = true
    }

    /// Kein weiterer Text mehr – wartet, bis alles gesprochen ist.
    func finishStream() async {
        guard loop != nil else { return }
        closeText()
        wakeText()
        let t = token
        await withCheckedContinuation { c in
            if loop == nil || token != t { c.resume() } else { streamDone?.resume(); streamDone = c }
        }
    }

    /// Kurzer, vorab berechneter Laut (Füllwort) – nur solange in dieser Ausgabe noch nichts zu hören war.
    func playClip(_ buf: AVAudioPCMBuffer) {
        guard loop != nil, scheduled == 0 else { return }
        enqueue(Part(plain: "", emotion: nil, marks: [], isClip: true), buf, token: token)
    }

    /// Kurzer Laut außerhalb einer Ausgabe (z. B. „mhm“, während der Nutzer erzählt) – leise, ohne den Schwarm umzustellen.
    func playBackchannel(_ buf: AVAudioPCMBuffer, volume: Float = 0.55) {
        guard loop == nil, !isSpeaking else { return }
        connectIfNeeded()
        do { try AudioHub.shared.use("speech") } catch { return }
        player.volume = volume
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in
                guard self.loop == nil else { return }
                self.player.volume = 1
                AudioHub.shared.release("speech")
            }
        }
        if !player.isPlaying { player.play() }
    }

    /// Nutzer setzt an: sofort leiser (wie jemand, der merkt, dass der andere etwas sagen will) – oder wieder normal.
    func duck(_ on: Bool) {
        fadeTask?.cancel()
        player.volume = on ? 0.3 * normalVolume : normalVolume
    }

    /// Nutzer unterbricht: kurz ausklingen lassen statt mitten in der Silbe abzuschneiden, dann stoppen.
    func fadeOut() {
        guard isActive || isSpeaking else { return }
        let t = token
        fadeTask?.cancel()
        fadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let start = self.player.volume
            for i in 1...6 {
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, self.token == t else { return }
                self.player.volume = start * Float(6 - i) / 6
            }
            if self.token == t { self.stop() }
        }
    }

    /// Was bis jetzt wirklich zu hören war (ganze gespielte Stücke plus der Anteil des laufenden, auf Wortgrenze gekürzt).
    var spokenPrefix: String {
        var out = ""
        let now = Date()
        for item in timeline {
            guard let started = item.started else { break }
            let elapsed = now.timeIntervalSince(started)
            if elapsed >= item.seconds {
                out += (out.isEmpty ? "" : " ") + item.plain
            } else {
                let fraction = max(0, elapsed / max(0.1, item.seconds))
                let cut = Int(Double(item.plain.count) * fraction)
                var piece = String(item.plain.prefix(cut))
                if let space = piece.lastIndex(of: " ") { piece = String(piece[..<space]) } else { piece = "" }
                if !piece.isEmpty { out += (out.isEmpty ? "" : " ") + piece }
                break
            }
        }
        return out
    }

    func stop() {
        #if os(macOS)
        if loop != nil { CloneVoiceServer.shared.cancelAnswer() }
        #endif
        split = nil
        token = UUID()
        fadeTask?.cancel()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        directContinuation?.resume(); directContinuation = nil
        player.stop()
        player.volume = 1
        queued = []
        pulseTask?.cancel()
        let hadOutput = loop != nil || scheduled > 0
        loop?.cancel()
        loop = nil
        scheduled = 0
        played = 0
        textWaiter?.resume(); textWaiter = nil
        playbackWaiter?.resume(); playbackWaiter = nil
        streamDone?.resume(); streamDone = nil
        if hadOutput { finish() }
    }

    // MARK: Ablauf

    private func wakeText() {
        textWaiter?.resume()
        textWaiter = nil
    }

    private func run(_ t: UUID) async {
        // Wurde gerade eine andere App geöffnet: kurz warten, bis der Wechsel durch ist
        await BackgroundSpeech.waitAfterSwitch()
        guard token == t else { return }
        var ducked = false
        defer {
            #if os(macOS)
            if ducked { MusicDucker.shared.release() }
            #endif
        }
        var pending: Task<AVAudioPCMBuffer?, Never>?
        var pendingPart: Part?
        var pendingStarted = Date()
        var pendingTail = false   // `pending` ist der Rest eines Stücks, dessen Anfang schon fertig ist
        // Eigene Stimme rechnet langsamer als Echtzeit-Stimmen: erst losspielen, wenn das Vorausberechnete reicht,
        // damit mitten in der Antwort keine Lücke entsteht (siehe gaplessReady)
        var held: [(Part, AVAudioPCMBuffer)] = [], heldSince = Date()
        func flush() {
            for (p, b) in held { enqueue(p, b, token: t) }
            held = []
        }

        while token == t {
            if pending == nil {
                guard let part = nextPart(lead: lead(held.map(\.1))) else {
                    if streamFinished && rawCursorAtEnd { break }
                    // Gleich kommt mehr Text: kurz abwarten, sonst folgt auf den ersten Satz eine lange Pause.
                    // Bleibt er aus (ein Werkzeug läuft), das Fertige sprechen.
                    if !held.isEmpty {
                        let left = heldSince.addingTimeInterval(2.5).timeIntervalSinceNow
                        if left <= 0 { flush(); continue }
                        Task { [weak self] in
                            try? await Task.sleep(for: .seconds(left + 0.01))
                            if self?.token == t { self?.wakeText() }
                        }
                    }
                    await withCheckedContinuation { c in textWaiter = c }
                    continue
                }
                if !ducked {
                    ducked = true
                    prepareAudio()
                }
                pendingPart = part
                pending = render(part)
                pendingStarted = Date()
                pendingTail = false
            }
            guard let task = pending, var part = pendingPart else { break }
            let buf = await task.value
            guard token == t else { return }
            pending = nil; pendingPart = nil; pendingTail = false
            // Erst der Anfang ist da: sein Rest kommt als Nächstes. Sonst das nächste Stück berechnen, während dieses läuft
            if let s = split, s.token == t {
                split = nil
                part = s.head
                pendingPart = s.tail; pending = s.audio; pendingStarted = Date(); pendingTail = true
            } else if let next = nextPart(lead: lead(held.map(\.1) + (buf.map { [$0] } ?? []))) { pendingPart = next; pending = render(next); pendingStarted = Date() }
            if let buf {
                #if os(macOS)
                if CloneVoiceServer.shared.isActive, played >= scheduled || !held.isEmpty {
                    if held.isEmpty { heldSince = Date() }
                    held.append((part, buf))
                    if gaplessReady(held: held.map(\.1), pending: pendingPart, tail: pendingTail, since: pendingStarted) { flush() }
                    continue
                }
                #endif
                enqueue(part, buf, token: t)
            } else if !part.isClip {
                flush()
                // Rendern ging nicht → Apple-Stimme direkt (ohne Lückenlosigkeit, aber hörbar)
                await waitForPlayback(t)
                guard token == t else { return }
                await speakDirect(part)
            }
        }
        guard token == t else { return }
        flush()
        await waitForPlayback(t)
        guard token == t else { return }
        loop = nil
        // Blöcke, nach denen nichts mehr gesagt wurde – auch bei stummen Antworten
        if muted, handedPlain.isEmpty { boardsAhead = board.blocks }
        for b in boardsAhead { SwarmBoard.shared.write(b) }
        boardsAhead = []
        finish()
        streamDone?.resume(); streamDone = nil
    }

    #if os(macOS)
    /// Reicht das schon fertige Audio, damit alles Weitere rechtzeitig fertig wird? Simuliert die Reihe der noch zu
    /// rechnenden Stücke (das laufende plus der noch ungesprochene Text) gegen die Abspielzeit.
    private func gaplessReady(held: [AVAudioPCMBuffer], pending: Part?, tail: Bool, since: Date) -> Bool {
        let server = CloneVoiceServer.shared
        var playEnd = held.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
        var clock = -Date().timeIntervalSince(since)
        var chunks: [Int] = []
        #if DEBUG
        defer { print("[OSKAR.Speech] Vorlauf \(String(format: "%.1f", held.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate })) s, Stücke \(chunks)") }
        #endif
        /// Wird das Stück rechtzeitig fertig, bevor alles davor gespielt ist?
        func fits(_ c: Int) -> Bool {
            chunks.append(c)
            // 15 % Sicherheitsaufschlag – die Rechenzeit schwankt, wenn der Mac nebenher arbeitet.
            // Stücke enden am Satzende: eine Zehntelsekunde zu spät klingt dort wie eine normale Sprechpause
            clock += server.estimateSeconds(chars: c) * 1.15
            if clock - playEnd > 0.1 { return false }
            playEnd += server.secondsPerChar * Double(c) + 0.15
            return true
        }
        if tail, let p = pending {
            // Rest eines angefangenen Stücks: der Server hat zugesichert, dass er fertig ist, bevor der Anfang verklungen ist
            clock += playEnd * 0.75
            playEnd += server.secondsPerChar * Double(p.plain.count)
        } else if let p = pending, !p.plain.isEmpty, !fits(p.plain.count) { return false }
        // Den Rest genauso teilen, wie er gleich geteilt wird
        var rest = raw[(rawCursor ?? raw.startIndex)...]
        while let end = Self.cut(rest, first: false, finished: true, limit: Self.cloneLimit(lead: playEnd - clock), minSentence: 50, wholeSentences: true),
              end > rest.startIndex {
            let c = rest[..<end].replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).count
            if c > 0, !fits(c) { return false }
            rest = rest[end...]
        }
        // Das Modell schreibt noch: mit einem weiteren längeren Satz rechnen
        return streamFinished || fits(130)
    }
    #endif
    /// Stückgröße für die eigene Stimme: so viele Sätze am Stück (eine durchgehende Satzmelodie), wie fertig werden,
    /// solange der schon fertige Ton (`lead` Sekunden) noch läuft.
    static func cloneLimit(lead: Double) -> Int {
        #if os(macOS)
        min(240, max(100, CloneVoiceServer.shared.chars(in: (lead - 0.2) / 1.2)))
        #else
        160
        #endif
    }

    /// Wie lange der fertige Ton noch reicht: was läuft und wartet, plus diese noch nicht eingereihten Puffer.
    private func lead(_ extra: [AVAudioPCMBuffer]) -> Double {
        let now = Date()
        return timeline.reduce(0) { $0 + max(0, $1.seconds - ($1.started.map { now.timeIntervalSince($0) } ?? 0)) }
            + extra.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
    }

    private var rawCursorAtEnd: Bool { (rawCursor ?? raw.startIndex) >= raw.endIndex || muted }

    private func waitForPlayback(_ t: UUID) async {
        guard token == t, played < scheduled else { return }
        await withCheckedContinuation { c in playbackWaiter = c }
    }

    /// Audio vorbereiten, sobald es wirklich etwas zu sagen gibt.
    private func prepareAudio() {
        #if os(macOS)
        // Musik leiser, solange OSKAR spricht (iOS macht das über duckOthers selbst)
        MusicDucker.shared.duck()
        #endif
        #if os(iOS)
        // duckOthers: Musik wird beim Sprechen nur leiser, nicht pausiert. Kein .spokenAudio – das
        // lässt manche Apps pausieren statt leiser werden.
        let s = AVAudioSession.sharedInstance()
        if conversationAudio {
            if s.category != .playAndRecord || s.mode != .voiceChat {
                try? s.setCategory(.playAndRecord, mode: .voiceChat, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            }
        } else if s.category != .playAndRecord {
            try? s.setCategory(.playback, mode: .default, options: [.duckOthers])
        }
        try? s.setActive(true)
        #endif
    }

    // MARK: Text in Stücke teilen

    /// Text bis vor eine noch offene Markierung („… [freu“) – der Rest kommt mit dem nächsten Stück.
    private var stableRaw: Substring {
        if streamFinished { return raw[...] }
        if let open = raw.lastIndex(of: "["), !raw[open...].contains("]") { return raw[..<open] }
        return raw[...]
    }

    /// Nächstes sprechbares Stück: alle fertigen Sätze, die gerade da sind (das erste kurz, damit OSKAR sofort anfängt).
    /// `ahead`: Sekunden fertiger Ton, die noch zu spielen sind (bestimmt bei der eigenen Stimme die Stücklänge).
    private func nextPart(lead ahead: Double = 0) -> Part? {
        guard !muted else { return nil }
        let stable = stableRaw
        let start = rawCursor ?? raw.startIndex
        guard start < stable.endIndex else { return nil }
        // „[still]“ am Anfang: Antwort nicht vorlesen
        if rawCursor == nil {
            let head = stable.trimmingCharacters(in: .whitespacesAndNewlines)
            if head.hasPrefix(Emotion.silentMarker) { muted = true; return nil }
            if !streamFinished, Emotion.silentMarker.hasPrefix(head) { return nil }
        }
        let available = stable[start...]
        let first = partsHanded == 0
        #if os(macOS)
        let clone = CloneVoiceServer.shared.isActive
        #else
        let clone = false
        #endif
        // Eigene Stimme: jeder Aufruf kostet ~2 s Grundzeit – kurze Sätze am Anfang zusammenfassen
        guard let cutEnd = Self.cut(available, first: first, finished: streamFinished,
                                 limit: clone && !first ? Self.cloneLimit(lead: ahead) : nil,
                                 minSentence: clone ? 50 : 12, wholeSentences: clone) else { return nil }
        // Unsicherer Satz möglichst als eigenes Stück – sonst klänge der sichere davor oder danach auch zögernd
        let end = Certainty.partEnd(available, end: cutEnd, minimum: clone ? 50 : 12, carried: carryUnsure)
        rawCursor = end
        let piece = String(available[..<end])
        if piece.contains(Emotion.silentMarker) { muted = true }
        let parsed = EmotionText(MarkdownText.speakable(piece.replacingOccurrences(of: Emotion.silentMarker, with: "")))
        let plain = parsed.plain.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = parsed.plain.prefix { $0.isWhitespace }.utf16.count
        let emotion = parsed.emotion(at: lead) ?? carryEmotion
        carryEmotion = parsed.last ?? carryEmotion
        let certainty = Certainty.cue(parsed.certainty, lead: lead, carried: carryUnsure)
        carryUnsure = Certainty.carries(piece: piece, marks: parsed.certainty, carried: carryUnsure)
        // Gesetzte Pausen in den Rahmen der Persona bringen; über das Kontingent hinaus zählt nur die normale Satzpause
        var pause = SpeechPause.atEnd(piece)
        if let ms = pause {
            let style = SpeechPause.style
            explicitPauses += 1
            pause = explicitPauses <= style.maxPerAnswer
                ? min(style.range.upperBound, max(style.range.lowerBound, ms)) : nil
        }
        let drawn = parsed.boards.filter { board.blocks.indices.contains($0.block) }.map { (offset: max(0, $0.offset - lead), lines: board.blocks[$0.block]) }
        guard !plain.isEmpty else {
            boardsAhead += drawn.map(\.lines)
            // Nur eine Pause (z. B. zwei hintereinander oder ganz am Anfang): reine Stille einreihen
            if let pause { return Part(plain: "", emotion: nil, marks: [], isClip: true, pauseAfter: pause) }
            return nextPart(lead: ahead)
        }
        // Sprache je Stück: kurze Stücke („Okay.“) behalten die bisherige, längere werden neu erkannt
        let partLanguage = plain.count >= 20 || language == nil ? Self.detectLanguage(plain, fallback: language) : language!
        language = partLanguage
        partsHanded += 1
        handedPlain += (handedPlain.isEmpty ? "" : " ") + plain
        lastPlain = handedPlain
        let marks = parsed.marks.map { (offset: max(0, $0.offset - lead), emotion: $0.emotion) }.filter { $0.offset > 0 }
        let early = boardsAhead.map { (offset: 0, lines: $0) }
        boardsAhead = []
        return Part(plain: plain, emotion: emotion, marks: marks, pauseAfter: pause, language: partLanguage,
                    laugh: Prefs.laughter ? Laughter.tag(in: piece) : nil, first: partsHanded == 1, certainty: certainty, boards: early + drawn)
    }

    /// Wo das nächste Stück endet (nil = noch kein fertiger Satz da).
    static func cut(_ text: Substring, first: Bool, finished: Bool, limit: Int? = nil, minSentence: Int = 12, wholeSentences: Bool = false) -> String.Index? {
        let limit = limit ?? (first ? 160 : 320)
        // Eigene Stimme: jedes Stück bekommt eine eigene Satzmelodie – mitten im Satz geteilt klingt es abgehackt.
        // Nur ein Satz, der länger ist als das hier, wird noch am Komma geteilt (sonst rechnet das Stück zu lange).
        let longest = 280
        var lastEnd: String.Index?, earlier: String.Index?
        var clause: String.Index?
        var count = 0
        // Folgt direkt auf das Satzende eine Pause, gehört sie zu diesem Stück (ersetzt dann die Satzpause statt sich zu addieren)
        func withPause(_ e: String.Index) -> String.Index {
            var j = e
            while j < text.endIndex, text[j] == " " { j = text.index(after: j) }
            guard j < text.endIndex, text[j] == "[", let p = SpeechPause.leading(text[j...]) else { return e }
            return text.index(j, offsetBy: p.length)
        }
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            // Sprechpause („[pause 400]“): Stück endet genau hinter der Markierung, damit die Stille an der richtigen Stelle sitzt
            if c == "[", let p = SpeechPause.leading(text[i...]) {
                return text.index(i, offsetBy: p.length)
            }
            let next = text.index(after: i)
            count += 1
            let atBreak = next == text.endIndex ? finished : text[next].isWhitespace
            if c == "\n" {
                lastEnd = next
            } else if c == ".", atBreak, case let goesOn = Ordinals.continues(text, dot: i, finished: finished), goesOn != false {
                // „im 5. Stock“, „5. Milch“: Ordnungszahl statt Satzende. Fehlt das nächste Wort noch, darauf warten.
                if goesOn == nil { break }
            } else if ".!?…".contains(c), atBreak {
                // Mindestlänge: „Okay.“ allein klingt abgehackt – an den nächsten Satz hängen, wenn der schon da ist
                if count >= minSentence || next == text.endIndex { earlier = lastEnd; lastEnd = next }
            } else if ",;:–—".contains(c), atBreak, count >= 40 {
                clause = next
            }
            if let e = lastEnd, count >= limit {
                // Bliebe nur ein kurzer Rest übrig, ihn nicht allein sprechen (klänge angehängt): lieber einen Satz früher teilen
                let rest = text[e...].trimmingCharacters(in: .whitespacesAndNewlines)
                if wholeSentences, !first, finished, !rest.isEmpty, rest.count < minSentence, let before = earlier { return withPause(before) }
                return withPause(e)
            }
            if wholeSentences, lastEnd == nil, let c = clause, count >= longest { return c }
            if first, let e = lastEnd { return withPause(e) }
            i = next
        }
        if finished { return text.endIndex }
        if let e = lastEnd { return withPause(e) }
        // Erstes Stück: langer Satz ohne Ende → am Komma beginnen, damit OSKAR nicht stumm wartet
        if first, !wholeSentences, let c = clause { return c }
        return nil
    }

    // MARK: Vorladen

    /// Vorab berechnete Sätze, die vermutlich gleich gebraucht werden. Jeder wird höchstens einmal verwendet.
    private var preloaded: [String: (key: String, audio: Task<AVAudioPCMBuffer?, Never>)] = [:]

    private static func preloadKey(_ lang: String) -> String { "\(Personas.activeVoiceID)|\(Prefs.speechRate)|\(lang.prefix(2))" }

    /// Satz schon jetzt berechnen; kommt er gleich genau so dran, ist er sofort zu hören.
    func preload(_ text: String) {
        guard preloaded[text] == nil else { return }
        let lang = Self.detectLanguage(text, fallback: Prefs.language)
        preloaded[text] = (Self.preloadKey(lang), Task { @MainActor in
            Task.isCancelled ? nil : await self.synthesize(text, emotion: nil, language: lang)
        })
    }

    /// Nicht gebrauchte Sätze verwerfen.
    func discardPreloaded() {
        for p in preloaded.values { p.audio.cancel() }
        preloaded = [:]
    }

    func takePreloaded(_ part: Part, language lang: String) async -> AVAudioPCMBuffer? {
        guard part.emotion == nil, part.certainty == nil, let p = preloaded[part.plain], p.key == Self.preloadKey(lang) else { return nil }
        preloaded[part.plain] = nil
        return await p.audio.value
    }

    // MARK: Rendern

    private func render(_ part: Part) -> Task<AVAudioPCMBuffer?, Never> {
        let lang = part.language ?? language ?? Prefs.language
        return Task { @MainActor in
            if part.plain.isEmpty, let ms = part.pauseAfter { return Self.silence(ms) }
            var ready = await self.takePreloaded(part, language: lang)
            #if os(macOS)
            // Erstes Stück der Antwort in eigener Stimme: losreden, sobald der Anfang reicht
            if ready == nil, part.first, let voice = CloneVoice.voice(for: Personas.activeVoiceID), CloneVoiceServer.shared.isActive {
                let t = self.token
                if let early = await CloneVoiceServer.shared.synthesizeEarly(
                    Pronunciation.forClone(lang.hasPrefix("de") ? Anglicisms.apply(part.plain) : part.plain, language: lang), voice: voice,
                    emotion: part.certainty.map { $0.value.cloneEmotion(part.emotion) } ?? part.emotion, language: lang) {
                    ready = Self.convert(early.start)
                    if let rest = early.rest, self.token == t {
                        let seconds = Double(early.start.frameLength) / early.start.format.sampleRate
                        let all = max(seconds + 1, CloneVoiceServer.shared.secondsPerChar * Double(part.plain.count))
                        let (head, tail) = Self.splitPart(part, share: seconds / all)
                        self.split = (t, head, tail, self.finishTail(tail, rest))
                    }
                }
            }
            #endif
            let open = self.split?.token == self.token
            if ready == nil { ready = await self.synthesize(part.plain, emotion: part.emotion, language: lang, certainty: part.certainty?.value, answer: true) }
            guard let raw = ready else { return nil }
            var buf = Self.polish(raw, endingWith: part.plain, pauseMs: part.pauseAfter, openEnd: open)
            if part.certainty?.hesitates == true { buf = Certainty.hesitate(buf) }   // kurz innehalten, bevor der unsichere Satz kommt
            Breaths.spoke(Double(buf.frameLength) / buf.format.sampleRate)
            #if os(macOS)
            // Eigene Stimme: Lachen bzw. echten Atemzug aus der Stimmprobe davorsetzen
            if !part.isClip, let voice = CloneVoice.voice(for: Personas.activeVoiceID), CloneVoiceServer.shared.isActive {
                if let kind = part.laugh, let clip = Laughter.buffer(kind, voice: voice),
                   let (joined, lead) = Laughter.prepend(clip, to: buf) {
                    buf = joined
                    self.leadFor[ObjectIdentifier(buf)] = (lead, true)
                } else if let clip = Breaths.breathBefore(part.plain, voice: voice, firstOfAnswer: part.first),
                          let (joined, lead) = Breaths.prepend(clip, to: buf) {
                    buf = joined
                    self.leadFor[ObjectIdentifier(buf)] = (lead, false)
                }
            }
            #endif
            Self.addRoomTone(buf)
            // Satzmelodie fürs Mitgehen des Schwarms (außerhalb des Haupt-Threads berechnet)
            if let p = buf.floatChannelData?[0] {
                let samples = Array(UnsafeBufferPointer(start: p, count: Int(buf.frameLength)))
                let rate = buf.format.sampleRate
                self.prosodyFor[ObjectIdentifier(buf)] = await Task.detached { Prosody.analyze(samples, rate: rate) }.value
            }
            return buf
        }
    }

    /// Rest eines angefangenen Stücks: schließt ohne Pause, Atemzug oder Einblenden an den Anfang an.
    private func finishTail(_ part: Part, _ audio: Task<AVAudioPCMBuffer?, Never>) -> Task<AVAudioPCMBuffer?, Never> {
        Task { @MainActor in
            guard let raw = await audio.value.flatMap({ Self.convert($0) }) else { return nil }
            let buf = Self.polish(raw, endingWith: part.plain, pauseMs: part.pauseAfter, openStart: true)
            Breaths.spoke(Double(buf.frameLength) / buf.format.sampleRate)
            Self.addRoomTone(buf)
            if let p = buf.floatChannelData?[0] {
                let samples = Array(UnsafeBufferPointer(start: p, count: Int(buf.frameLength)))
                let rate = buf.format.sampleRate
                self.prosodyFor[ObjectIdentifier(buf)] = await Task.detached { Prosody.analyze(samples, rate: rate) }.value
            }
            return buf
        }
    }

    /// Ein Stück Text als Audio in OSKARs aktueller Stimme (auch für vorab berechnete Füllwörter).
    func synthesize(_ text: String, emotion: Emotion?, language lang: String, certainty: Certainty? = nil, answer: Bool = false) async -> AVAudioPCMBuffer? {
        #if os(macOS)
        // Eigene (geklonte) Stimme – ist der Server noch nicht bereit, spricht solange die normale Stimme
        if let voice = CloneVoice.voice(for: Personas.activeVoiceID),
           let buf = await CloneVoiceServer.shared.synthesize(
               Pronunciation.forClone(lang.hasPrefix("de") ? Anglicisms.apply(text) : text, language: lang),
               voice: voice, emotion: certainty.map { $0.cloneEmotion(emotion) } ?? emotion, language: lang, answer: answer) {
            return Self.convert(buf)
        }
        #endif
        if Self.useThorsten(for: lang) {
            let style = (emotion ?? .neutral).thorstenStyle.style
            let buf = await ThorstenVoice.shared.synthesize(Anglicisms.apply(text), speed: Self.thorstenSpeed(emotion) * (certainty?.pace ?? 1), style: style)
            return buf.flatMap { Self.convert($0) }
        }
        return await renderApple(text, emotion: emotion, language: lang, pace: certainty?.pace ?? 1)
    }

    func renderApple(_ text: String, emotion: Emotion?, language lang: String, pace: Float = 1) async -> AVAudioPCMBuffer? {
        let spoken = lang.hasPrefix("de") ? Anglicisms.apply(text) : text   // englische Begriffe englisch aussprechen
        let u = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(spoken, german: lang.hasPrefix("de")))
        u.voice = Self.bestVoice(for: lang)
        let v = (emotion ?? .neutral).voice
        // Minimal streuen (±15 Cent, ±2 % Tempo) – nie zweimal exakt gleich
        u.pitchMultiplier = Float(pow(2, (Double(v.pitchCents) + .random(in: -15...15)) / 1200))
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                     AVSpeechUtteranceDefaultSpeechRate * Self.appleRate(v.rate) * Float(MoodState.tempoFactor) * pace * .random(in: 0.98...1.02))
        let collector = BufferCollector()
        let ok: Bool = await withCheckedContinuation { cont in
            let once = OnceFlag()
            writer.write(u) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    if once.claim() { cont.resume(returning: true) }
                } else {
                    collector.add(pcm)
                }
            }
            // Manche Stimmen melden kein Ende – nach der erwarteten Dauer + Puffer aufhören zu warten
            let timeout = 3 + Double(text.count) * 0.12
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { if once.claim() { cont.resume(returning: !collector.isEmpty) } }
        }
        guard ok else { return nil }
        return collector.joined(to: Self.playFormat)
    }

    /// Rückfall: Apple-Stimme direkt sprechen (wenn das Rendern in Puffer nicht geht).
    private func speakDirect(_ part: Part) async {
        let lang = part.language ?? language ?? Prefs.language
        let spoken = lang.hasPrefix("de") ? Anglicisms.apply(part.plain) : part.plain
        let u = AVSpeechUtterance(attributedString: Pronunciation.prepareAttributed(spoken, german: lang.hasPrefix("de")))
        u.voice = Self.bestVoice(for: lang)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Self.appleRate(1)
        SwarmSignal.shared.mode = .speaking
        announceSound()
        timeline.append((part.plain, Double(part.plain.count) / 14, Date()))
        drawBoards(part, seconds: Double(part.plain.count) / 14)
        await withCheckedContinuation { c in
            directContinuation = c
            synth.speak(u)
        }
    }

    // MARK: Wiedergabe

    /// Raumklang (Testschalter): ein Hauch Hall in einem kleinen Raum – Stimme klingt „im Zimmer“ statt direkt im Ohr.
    private let room = AVAudioUnitReverb()
    /// Wandelt die Stimme (24 kHz mono) ins Stereo-Format, das der Hall verlangt. Direkt verbunden wirft
    /// AVAudioEngine eine Objective-C-Ausnahme – AppKit verschluckt sie, und kurz darauf stürzt die App ab.
    private let roomMix = AVAudioMixerNode()

    private func connectIfNeeded() {
        guard !connected else { return }
        room.loadFactoryPreset(.smallRoom)
        let hw = engine.mainMixerNode.outputFormat(forBus: 0)
        let stereo = AVAudioFormat(standardFormatWithSampleRate: hw.sampleRate > 0 ? hw.sampleRate : 48_000, channels: 2)
            ?? Self.playFormat
        engine.connect(player, to: roomMix, format: Self.playFormat)
        engine.connect(roomMix, to: room, format: stereo)
        engine.connect(room, to: engine.mainMixerNode, format: stereo)
        connected = true
        applyRoom()
    }

    /// Raumklang nach den Einstellungen setzen (aus = komplett umgangen).
    func applyRoom(on: Bool = Prefs.roomSound, amount: Double = Prefs.roomAmount) {
        room.wetDryMix = Float(max(0, min(15, amount)))
        room.bypass = !on
    }

    /// Probehören: derselbe Satz einmal trocken, einmal mit Raumklang.
    func previewRoom(amount: Double) async {
        connectIfNeeded()
        let text = Prefs.language.hasPrefix("de") ? "So klinge ich ohne Raum. Und so klinge ich im Raum." : "This is me without the room. And this is me in the room."
        let lang = Prefs.language
        guard let buf = await synthesize(text, emotion: nil, language: lang) else { return }
        for on in [false, true] {
            applyRoom(on: on, amount: amount)
            do { try AudioHub.shared.use("speech") } catch { return }
            player.volume = normalVolume
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in c.resume() }
                if !player.isPlaying { player.play() }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        applyRoom()
        if loop == nil { AudioHub.shared.release("speech") }
    }

    private func enqueue(_ part: Part, _ buf: AVAudioPCMBuffer, token t: UUID) {
        connectIfNeeded()
        let freshStart: Bool
        do { freshStart = try AudioHub.shared.use("speech") } catch {
            SpotifyService.log("Audio: \(error.localizedDescription)")
            return
        }
        // Gerade gestartete Ausgabe (v. a. die eingebauten Lautsprecher) schluckt die ersten ~100 ms – dann wäre der
        // Anlaut des ersten Worts weg. Darum vorher kurz Raumrauschen abspielen, in das die Stimme hineinläuft.
        if freshStart || !player.isPlaying, buf.format == Self.playFormat, let lead = Self.silence(freshStart ? 180 : 80) {
            player.scheduleBuffer(lead, completionHandler: nil)
        }
        let index = timeline.count
        #if DEBUG
        if scheduled == played {
            let since = String(format: "%.2f", Date().timeIntervalSince(streamStarted))
            print(timeline.isEmpty ? "[OSKAR.Speech] Start nach \(since) s" : "[OSKAR.Speech] LÜCKE vor „\(part.plain.prefix(30))“ (\(since) s)")
        }
        #endif
        if !part.isClip { timeline.append((part.plain, Double(buf.frameLength) / buf.format.sampleRate, nil)) }
        if scheduled == played { begin(part, buf, timelineIndex: part.isClip ? nil : index) }
        else { queued.append((part, buf)); queuedIndex.append(part.isClip ? nil : index) }
        scheduled += 1
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor [weak self] in
                guard let self, self.token == t else { return }
                self.played += 1
                if !self.queued.isEmpty {
                    let q = self.queued.removeFirst()
                    let idx = self.queuedIndex.removeFirst()
                    self.begin(q.part, q.buf, timelineIndex: idx)
                }
                if self.played >= self.scheduled { self.playbackWaiter?.resume(); self.playbackWaiter = nil }
            }
        }
        if !player.isPlaying { player.play() }
    }
    private var queuedIndex: [Int?] = []

    private func announceSound() {
        guard !soundAnnounced else { return }
        soundAnnounced = true
        TurnTiming.soundStarted(scheduled <= 1 && timeline.isEmpty ? "Füllwort" : "Antwort")
    }

    /// Ein Stück fängt an zu klingen: Gefühl an den Schwarm, im Takt pulsieren, Zeit für „wirklich gesagt“ merken.
    private func begin(_ part: Part, _ buf: AVAudioPCMBuffer, timelineIndex: Int?) {
        #if DEBUG
        print(String(format: "[OSKAR.Stimme] %.2f s Audio: %@", Double(buf.frameLength) / buf.format.sampleRate, part.isClip ? "(Füllwort)" : part.plain))
        #endif
        SwarmSignal.shared.mode = .speaking
        announceSound()
        if let i = timelineIndex, i < timeline.count { timeline[i].started = Date() }
        if let e = part.emotion, e != SwarmSignal.shared.currentEmotion {
            SwarmSignal.shared.feel(e, hold: 600)
            MoodState.felt(e, weight: 0.6)   // färbt die Grundstimmung der nächsten Stunde ein wenig
        }
        // Stimmungswechsel mitten im Stück: Schwarm zeitlich passend nachziehen (Position im Text ≈ Position im Audio).
        let length = max(1, (part.plain as NSString).length)
        let seconds = Double(buf.frameLength) / buf.format.sampleRate
        let t = token
        for m in part.marks {
            let delay = seconds * Double(m.offset) / Double(length)
            let emotion = m.emotion
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.token == t else { return }
                SwarmSignal.shared.feel(emotion, hold: 600)
            }
        }
        drawBoards(part, seconds: seconds)
        // Unsicherheit zeigt der Schwarm nur, solange der Satz klingt (läuft über `hold` von selbst ab)
        if let c = part.certainty {
            let delay = seconds * Double(min(c.offset, length)) / Double(length)
            Task { @MainActor [weak self] in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard let self, self.token == t else { return }
                c.value.show(for: seconds - delay + 0.3)
            }
        }
        pulseTask?.cancel()
        let env = ThorstenVoice.envelope(buf)
        let prosody = prosodyFor.removeValue(forKey: ObjectIdentifier(buf))
        if prosodyFor.count > 32 { prosodyFor.removeAll() }
        // Atemzug bzw. Lachen vorn im Puffer – der Schwarm atmet sichtbar mit bzw. lacht
        let lead = leadFor.removeValue(forKey: ObjectIdentifier(buf))
        if leadFor.count > 32 { leadFor.removeAll() }
        if let lead {
            SwarmSignal.shared.gesture(lead.laugh ? .laugh : .inhale(0.7, hold: Float(lead.seconds)))
        } else if part.laugh != nil {
            SwarmSignal.shared.gesture(.laugh)   // ohne Clip (andere Stimme): nur sichtbar lachen
        }
        let started = Date()
        // An der Uhr statt an Schlafpausen ausgerichtet – bleibt über lange Stücke synchron zum Ton
        pulseTask = Task { @MainActor in
            let sig = SwarmSignal.shared
            defer { sig.pitch = 0; sig.stress = 0 }
            while !Task.isCancelled {
                let i = Int(Date().timeIntervalSince(started) / Prosody.frame)
                guard i < env.count else { break }
                if env[i] > 0.2 { sig.pulse(0.3 + 0.6 * env[i]) }
                if let p = prosody, i < p.pitch.count { sig.pitch = p.pitch[i]; sig.stress = p.stress[i] }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// Schreibt an die Tafel, sobald die Stimme die Stelle erreicht. Wer unterbricht, sieht nur, was schon dran war.
    private func drawBoards(_ part: Part, seconds: Double) {
        let length = max(1, (part.plain as NSString).length), t = token
        for b in part.boards {
            let delay = seconds * Double(min(b.offset, length)) / Double(length)
            guard delay > 0.05 else { SwarmBoard.shared.write(b.lines); continue }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.token == t else { return }
                SwarmBoard.shared.write(b.lines)
            }
        }
    }

    private func finish() {
        let spoke = soundAnnounced || scheduled > 0
        if handedPlain.count >= 15 { Self.lastReplyLanguage = Self.detectLanguage(handedPlain, fallback: language) }
        handedPlain = ""
        AudioHub.shared.release("speech")
        #if os(iOS)
        // Audio freigeben, damit andere Apps (Spotify) wieder in voller Lautstärke spielen dürfen.
        if spoke, !conversationAudio { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        if SwarmSignal.shared.mode == .speaking { SwarmSignal.shared.mode = .idle }
        // Gefühl nach dem Sprechen noch kurz nachklingen lassen
        if spoke { SwarmSignal.shared.linger(7) }
    }

    // MARK: Tempo

    /// Angleichung ans Sprechtempo des Nutzers – nur im Gesprächsmodus.
    static var tempo: Double { shared.conversationAudio ? TurnTiming.tempoFactor : 1 }

    /// Tempo der Apple-Stimme: Grundtempo aus den Einstellungen, Emotion nur leicht darauf.
    static func appleRate(_ emotionRate: Float) -> Float {
        let base = Float(Prefs.speechRate) * Float(tempo)
        // Apple-Rate wirkt nicht linear – Abweichungen etwas dämpfen
        return 1 + (base * (1 + (emotionRate - 1) * 0.6) - 1) * 0.55
    }

    /// Tempo für Thorsten: Grundtempo × leichte Emotions-Variation (direkt im Modell – klingt natürlich,
    /// im Gegensatz zu nachträglichem Zeitstrecken) × leichte Angleichung ans Tempo des Nutzers.
    static func thorstenSpeed(_ e: Emotion?) -> Float {
        // Minimal streuen (±2 %) – nie zweimal exakt gleich; Grundstimmung färbt das Tempo
        1.03 * Float(Prefs.speechRate) * Float(tempo) * (e ?? .neutral).thorstenStyle.speed
            * Float(MoodState.tempoFactor) * Float.random(in: 0.98...1.02)
    }

    #if DEBUG
    /// Selbsttest (OSKAR_SPEECH_TEST=1): streamt einen Text wie ein Modell und protokolliert Stücke und Lücken.
    static func selfTest() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let text = "Okay. [freude] Morgen wird es in Berlin sonnig, bei etwa zwölf Grad, am Nachmittag ziehen ein paar Wolken auf und es bleibt trocken. [neutral] Nimm trotzdem eine Jacke mit! Brauchst du sonst noch etwas?"
            let t0 = Date()
            shared.beginStream()
            for chunk in stride(from: 0, to: text.count, by: 6).map({ String(Array(text)[$0..<min($0 + 6, text.count)]) }) {
                shared.appendStream(chunk)
                try? await Task.sleep(for: .milliseconds(40))   // ~150 Zeichen/s wie ein schnelles Modell
            }
            await shared.finishStream()
            print(String(format: "[OSKAR.Selbsttest] Stream fertig nach %.2f s", Date().timeIntervalSince(t0)))
            await shared.speak("Und das hier ist der normale Weg, alles auf einmal. Klingt das flüssig?")
            print("[OSKAR.Selbsttest] speak fertig, gesagt: \(shared.lastPlain)")
        }
    }
    #endif

    // MARK: Audio aufbereiten

    /// Reine Stille im Wiedergabeformat (für „[pause …]“ ohne Text davor).
    static func silence(_ ms: Int) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(playFormat.sampleRate * Double(ms) / 1000)
        guard let out = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: max(1, frames)),
              let dst = out.floatChannelData?[0] else { return nil }
        dst.update(repeating: 0, count: Int(max(1, frames)))
        out.frameLength = max(1, frames)
        addRoomTone(out)
        return out
    }

    /// Ins einheitliche Wiedergabeformat umrechnen.
    static func convert(_ buf: AVAudioPCMBuffer) -> AVAudioPCMBuffer? { convertNonisolated(buf, to: playFormat) }

    /// Stille an den Rändern abschneiden und eine zur Satzgrenze passende Pause anhängen –
    /// gleichmäßige Übergänge statt zufälliger Lücken zwischen den Stücken. `openStart`/`openEnd`: dort geht der Satz weiter,
    /// also weder kürzen noch blenden noch Pause anhängen.
    static func polish(_ buf: AVAudioPCMBuffer, endingWith text: String, pauseMs: Int? = nil,
                       openStart: Bool = false, openEnd: Bool = false) -> AVAudioPCMBuffer {
        guard let data = buf.floatChannelData?[0], buf.frameLength > 0 else { return buf }
        let n = Int(buf.frameLength)
        let rate = buf.format.sampleRate
        // Lautheit je 10 ms – nach Fenstern statt nach Einzelwerten, sonst gilt jeder leise Nulldurchgang als „Stille“
        let w = max(1, Int(rate / 100)), frames = n / w
        guard frames > 2 else { return buf }
        var rms = [Float](repeating: 0, count: frames)
        for j in 0..<frames {
            var e: Float = 0
            for k in (j * w)..<((j + 1) * w) { e += data[k] * data[k] }
            rms[j] = sqrt(e / Float(w))
        }
        let level = rms.sorted()[frames * 95 / 100]
        guard level > 0.001 else { return buf }
        let threshold = level * 0.01   // -40 dB unter der Sprache: Ausklang und Atem zählen noch dazu
        guard let firstLoud = rms.firstIndex(where: { $0 >= threshold }),
              let lastLoud = rms.lastIndex(where: { $0 >= threshold }) else { return buf }
        // Vorne knapp, hinten großzügig: Silben und Atem klingen aus, statt abzureißen
        let first = openStart ? 0 : max(0, firstLoud * w - Int(rate * 0.03))
        let last = openEnd ? n - 1 : min(n - 1, (lastLoud + 1) * w + Int(rate * 0.12))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pause: Double
        switch trimmed.last {
        case "?": pause = 0.26
        case ".", "!", "…": pause = 0.22
        case ",", ";": pause = 0.10
        case ":", "–", "—": pause = 0.16
        default: pause = 0.08
        }
        // Satzpausen nach dem Sprechstil der Persona, leicht schwankend – Menschen machen nie zweimal gleich lange Pausen
        let natural = pause * SpeechPause.style.scale * Double.random(in: 0.85...1.15)
        let padding = openEnd ? 0 : Int(rate * (pauseMs.map { Double($0) / 1000 } ?? natural))
        let length = last - first + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: buf.format, frameCapacity: AVAudioFrameCount(length + padding)),
              let dst = out.floatChannelData?[0] else { return buf }
        dst.update(from: data + first, count: length)
        // Weich ein- (15 ms) und ausblenden (100 ms, Kosinus) – klingt wie natürliches Verklingen, nicht wie ein Schnitt
        let fadeIn = openStart ? 0 : min(length / 4, Int(rate * 0.015))
        for i in 0..<fadeIn { dst[i] *= 0.5 - 0.5 * cos(Float.pi * Float(i) / Float(max(1, fadeIn))) }
        let fadeOut = openEnd ? 0 : min(length / 3, Int(rate * 0.10))
        for i in 0..<fadeOut { dst[length - 1 - i] *= 0.5 - 0.5 * cos(Float.pi * Float(i) / Float(max(1, fadeOut))) }
        (dst + length).update(repeating: 0, count: padding)
        out.frameLength = AVAudioFrameCount(length + padding)
        return out
    }

    /// Ganz leises Raumrauschen (~ -64 dBFS, weich gefiltert) über den ganzen Puffer: Pausen klingen dann nach einem Raum,
    /// in dem jemand kurz schweigt, statt nach einem digitalen Loch. Unter der Sprache unhörbar; jedes Stück hat
    /// denselben Pegel, also gehen Stücke nahtlos ineinander über.
    static func addRoomTone(_ buf: AVAudioPCMBuffer) {
        guard let d = buf.floatChannelData?[0] else { return }
        var lp: Float = 0, rng = SystemRandomNumberGenerator()
        let amp: Float = 0.0011
        for i in 0..<Int(buf.frameLength) {
            let white = Float(Int32(truncatingIfNeeded: rng.next() as UInt64)) / Float(Int32.max)
            lp += 0.12 * (white - lp)   // Tiefpass: weiches Rauschen statt Zischen
            d[i] += lp * amp * 2.5
        }
    }

    /// Sprachen, die OSKAR beim Sprechen erkennt (die eigene Stimme kann alle; Apple-Stimmen, soweit installiert).
    static let languages: [NLLanguage: String] = [
        .german: "de-DE", .english: "en-US", .french: "fr-FR", .spanish: "es-ES", .italian: "it-IT", .dutch: "nl-NL",
        .polish: "pl-PL", .portuguese: "pt-PT", .swedish: "sv-SE", .danish: "da-DK", .norwegian: "nb-NO",
        .finnish: "fi-FI", .turkish: "tr-TR", .russian: "ru-RU", .greek: "el-GR",
    ]

    /// Sprache eines Textes. Deutsch/Englisch werden direkt verglichen; andere Sprachen nur bei längerem Text und
    /// klarer Erkennung – sonst verwechselt ein deutscher Satz mit Fremdwörtern schnell die Sprache.
    static func detectLanguage(_ text: String, fallback: String? = nil) -> String {
        let r = NLLanguageRecognizer()
        r.languageConstraints = Array(languages.keys)
        r.processString(text)
        let hyp = r.languageHypotheses(withMaximum: 4)
        if let (best, p) = hyp.max(by: { $0.value < $1.value }), best != .german, best != .english,
           p >= 0.85, text.count >= 25, let code = languages[best] {
            return code
        }
        let de = hyp[.german] ?? 0, en = hyp[.english] ?? 0
        if de == 0 && en == 0 { return fallback ?? Prefs.language }
        // Knapp: lieber bei der bisherigen Sprache bleiben
        if abs(de - en) < 0.15, let fallback, fallback.hasPrefix("de") || fallback.hasPrefix("en") { return fallback }
        return en > de ? "en-US" : "de-DE"
    }

    /// Roboterhafte Stimmen (Eloquence wie „Eddy“, „Grandpa“ u. ä.) und Spaßstimmen nie automatisch wählen.
    static func isRobotic(_ v: AVSpeechSynthesisVoice) -> Bool {
        v.identifier.contains("eloquence") || v.identifier.contains("speech.synthesis")
            || v.voiceTraits.contains(.isNoveltyVoice)
    }

    static func rank(_ v: AVSpeechSynthesisVoice, language: String) -> Int {
        var score = 0
        switch v.quality {
        case .premium: score += 300
        case .enhanced: score += 200
        default: score += 100
        }
        // Siri-Stimmen klingen am natürlichsten, danach die neuen Apple-Stimmen (Anna …)
        if v.identifier.contains("siri") { score += 40 }
        else if v.identifier.contains("com.apple.voice") { score += 25 }
        if v.language == language { score += 20 }
        if v.voiceTraits.contains(.isPersonalVoice) { score -= 50 }
        if isRobotic(v) { score -= 500 }
        return score
    }

    /// Alle brauchbaren Stimmen einer Sprache, beste zuerst. Zwischengespeichert: `speechVoices()` fragt synchron beim
    /// System nach und blockiert dabei den Hauptthread – in einer Ansicht bei jedem Neuaufbau aufgerufen, ruckelt sonst
    /// alles (z. B. die Persona-Seite, solange darüber die Persönlichkeit eingestellt wird).
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        voiceLock.lock(); defer { voiceLock.unlock() }
        if let v = rankedVoices[language] { return v }
        let prefix = String(language.prefix(2))
        let v = loadedVoices()
            .filter { $0.language.hasPrefix(prefix) && !isRobotic($0) }
            .sorted { rank($0, language: language) > rank($1, language: language) }
        rankedVoices[language] = v
        return v
    }

    /// Alle installierten Stimmen (zwischengespeichert, neu geladen, wenn das System Stimmen hinzufügt/entfernt).
    nonisolated static var installedVoices: [AVSpeechSynthesisVoice] {
        voiceLock.lock(); defer { voiceLock.unlock() }
        return loadedVoices()
    }

    private static let voiceLock = NSRecursiveLock()
    nonisolated(unsafe) private static var voiceCache: [AVSpeechSynthesisVoice]?
    nonisolated(unsafe) private static var rankedVoices: [String: [AVSpeechSynthesisVoice]] = [:]
    nonisolated(unsafe) private static var voiceObserver: NSObjectProtocol?

    /// Nur unter `voiceLock` aufrufen.
    nonisolated private static func loadedVoices() -> [AVSpeechSynthesisVoice] {
        if let v = voiceCache { return v }
        let v = AVSpeechSynthesisVoice.speechVoices()
        voiceCache = v
        if voiceObserver == nil {
            voiceObserver = NotificationCenter.default.addObserver(
                forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: nil) { _ in
                voiceLock.lock(); defer { voiceLock.unlock() }
                voiceCache = nil
                rankedVoices = [:]
            }
        }
        return v
    }

    static func bestVoice(for language: String) -> AVSpeechSynthesisVoice? { appleVoice(for: language) }

    static func appleVoice(for language: String) -> AVSpeechSynthesisVoice? {
        // Eigene Wahl gilt, solange sie zur Sprache passt und installiert ist.
        if !Personas.activeVoiceID.isEmpty, Personas.activeVoiceID != thorstenID, let v = AVSpeechSynthesisVoice(identifier: Personas.activeVoiceID),
           v.language.hasPrefix(String(language.prefix(2))) { return v }
        let prefix = String(language.prefix(2))
        let all = installedVoices.filter { $0.language.hasPrefix(prefix) }
        return all.max { rank($0, language: language) < rank($1, language: language) }
            ?? AVSpeechSynthesisVoice(language: language)
    }

    static func qualityLabel(_ v: AVSpeechSynthesisVoice) -> String {
        v.quality == .premium ? "Premium" : v.quality == .enhanced ? "Erweitert" : "Einfach"
    }

    /// Aktuell genutzte Stimmen für die Einstellungen.
    static func voiceSummary() -> String {
        ["de-DE", "en-US"].map { lang in
            if let v = CloneVoice.voice(for: Personas.activeVoiceID) { return "\(lang): \(v.name) (eigene Stimme, lokal geklont)" }
            if useThorsten(for: lang) { return "\(lang): Thorsten (natürlich, offline)" }
            guard let v = bestVoice(for: lang) else { return "\(lang): keine" }
            return "\(lang): \(v.name) (\(qualityLabel(v)))"
        }.joined(separator: "\n")
    }

    /// true, wenn für die Sprache nur einfache (komprimierte) Stimmen installiert sind.
    static func onlyBasicVoices(for language: String) -> Bool {
        !voices(for: language).contains { $0.quality != .default }
    }


    // MARK: Delegate (nur Rückfall-Wiedergabe)

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let amount = Float.random(in: 0.45...0.9) * min(1, Float(range.length) / 6 + 0.4)
        Task { @MainActor in SwarmSignal.shared.pulse(amount) }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.directContinuation?.resume(); self.directContinuation = nil }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.directContinuation?.resume(); self.directContinuation = nil }
    }
}

/// Sammelt die Puffer, die AVSpeechSynthesizer.write liefert (beliebiger Thread).
final class BufferCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [AVAudioPCMBuffer] = []
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return parts.isEmpty }
    func add(_ b: AVAudioPCMBuffer) { lock.lock(); parts.append(b); lock.unlock() }

    /// Alles in einen Puffer im Zielformat.
    func joined(to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        lock.lock(); let all = parts; lock.unlock()
        let converted = all.compactMap { SpeechOutput.convertNonisolated($0, to: format) }
        let total = converted.reduce(0) { $0 + Int($1.frameLength) }
        guard total > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)),
              let dst = out.floatChannelData?[0] else { return nil }
        var at = 0
        for b in converted {
            guard let src = b.floatChannelData?[0] else { continue }
            (dst + at).update(from: src, count: Int(b.frameLength))
            at += Int(b.frameLength)
        }
        out.frameLength = AVAudioFrameCount(at)
        return out
    }
}

/// Einmal-Schalter (threadsicher).
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

extension SpeechOutput {
    /// Wie `convert`, ohne Hauptthread (für Hintergrund-Sammler).
    nonisolated static func convertNonisolated(_ buf: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buf.format == format { return buf }
        guard let conv = AVAudioConverter(from: buf.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(buf.frameLength) * format.sampleRate / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        conv.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        return error == nil ? out : nil
    }
}
