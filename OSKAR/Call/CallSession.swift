#if os(macOS)
import AppKit
import AVFoundation
import Observation

/// Verbindung zur Gegenseite – die Telefon-App oder (im Selbsttest) eine gespielte Praxis.
@MainActor
protocol CallWire: AnyObject {
    /// Ab jetzt Ton der Gegenseite liefern.
    func open(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    /// Wählt und wartet auf die Leitung, solange `wanted` gilt.
    func dial(_ number: String, while wanted: () -> Bool) async -> Bool
    /// Steht die Leitung (Wählen zählt mit)?
    var isUp: Bool { get }
    func hangUp()
    func close()
}

/// OSKAR führt ein Telefonat: hören, entscheiden, sprechen – und nebenbei den Kalender im Blick behalten.
///
/// Was nicht dem Modell überlassen bleibt: der erste Satz (KI, in wessen Auftrag), ob ein Zeitpunkt frei ist, das Vorlesen
/// des Termins und der Kalendereintrag – nur nach Bestätigung durch die Gegenseite. Der Ton wird nie gespeichert,
/// die Mitschrift bleibt im Arbeitsspeicher bis zum nächsten Anruf.
@MainActor @Observable
final class CallSession {
    static let shared = CallSession()

    enum Phase: Equatable { case idle, preparing, dialing, listening, thinking, speaking, asking(String), handedOver, ending }
    struct Line: Identifiable, Equatable {
        enum Who { case oskar, other, note }
        let id = UUID()
        let who: Who
        var text: String
    }

    private(set) var phase = Phase.idle
    private(set) var lines: [Line] = []
    /// Was die Gegenseite gerade sagt (noch nicht fertig).
    private(set) var partial = ""
    private(set) var who = ""
    var isActive: Bool { phase != .idle }

    /// Ergebnis nach dem Auflegen, in OSKARs Worten an den Nutzer.
    @ObservationIgnored var onFinished: ((String) -> Void)?
    /// Vor dem Anruf: laufendes Gespräch mit dem Nutzer beenden (beide bräuchten das Mikrofon).
    @ObservationIgnored var onBegin: (() -> Void)?
    /// Selbsttest: nichts in den Kalender schreiben.
    @ObservationIgnored var dryRun = false
    /// Zuletzt fest vereinbart.
    private(set) var booked: Date?

    @ObservationIgnored private var plan = CallPlan(who: "", number: "", request: "", title: "", caller: "")
    @ObservationIgnored private var planner = CallPlanner(busy: [])
    @ObservationIgnored private var brain: CallBrain?
    @ObservationIgnored private var wire: CallWire?
    @ObservationIgnored private var mouth = CallMouth()
    @ObservationIgnored private var hearing = CallHearing()
    @ObservationIgnored private var transcriber = CallTranscriber()
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var textAt = Date.distantPast
    @ObservationIgnored private var notes: [String] = []
    @ObservationIgnored private var answer: String?
    @ObservationIgnored private var lookedUp: [String] = []
    @ObservationIgnored private var opened = false
    @ObservationIgnored private var waiting = false
    @ObservationIgnored private var over = false
    @ObservationIgnored private var pending: Date?
    @ObservationIgnored private var hint = ""
    @ObservationIgnored private var result = ""
    @ObservationIgnored private var clips: [String: AVAudioPCMBuffer] = [:]
    @ObservationIgnored private var lastFiller = Date.distantPast

    private static let readOut = "Dieser Termin wurde schon vorgelesen. Hat die Gegenseite ihn bestätigt, nutze bestaetigt. Ist noch etwas unklar, nutze sprechen."
    private static let moment = "Einen kleinen Moment, bitte."
    private static let askUser = "Da muss ich kurz nachfragen. Einen kleinen Moment, bitte."
    private static let stillThere = "Hallo, sind Sie noch dran?"
    /// Länger hängt OSKAR in keiner Leitung.
    private static let maxMinutes = 20.0

    // MARK: Start und Ende

    /// Nach der Freigabe durch den Nutzer. Kehrt sofort zurück, das Ergebnis kommt über `onFinished`.
    func begin(_ plan: CallPlan, wire: CallWire? = nil, planner: CallPlanner? = nil) {
        guard !isActive else { return }
        onBegin?()
        self.plan = plan
        self.wire = wire ?? PhoneWire()
        who = plan.who
        lines = []; partial = ""; text = ""; notes = []; clips = [:]
        answer = nil; lookedUp = []; opened = false; waiting = false; over = false; pending = nil; booked = nil; hint = ""; result = ""
        phase = .preparing
        Task { await run(planner) }
    }

    private func run(_ given: CallPlanner?) async {
        do {
            try await prepare(given)
            phase = .dialing
            guard await wire?.dial(plan.number, while: { !self.over }) == true else {
                if over { throw CallError(result) }
                throw CallError("Der Anruf kam nicht zustande. Klick in der Telefon-App auf „Anrufen“; geht das nicht, muss am iPhone „Anrufe auf anderen Geräten“ für diesen Mac an sein.")
            }
            await talk()
        } catch {
            result = error.localizedDescription
        }
        await finish()
    }

    private func prepare(_ given: CallPlanner?) async throws {
        // OSKARs eigene Antwort („Ich rufe jetzt an …“) erst ausreden lassen
        for _ in 0..<60 where SpeechOutput.shared.isSpeaking || SpeechOutput.shared.isActive { try? await Task.sleep(for: .milliseconds(150)) }
        if let given { planner = given } else { planner = try await CallPlanner.load() }
        let brain = CallBrain(plan: plan)
        self.brain = brain
        guard await brain.warmUp(overview: planner.overview(minutes: plan.minutes)) else { throw CallError("Gerade ist kein Modell erreichbar, das das Gespräch führen kann. Ich habe nicht angerufen.") }
        for t in Self.sentences(plan.opening) + Self.sentences(Self.moment) + Self.sentences(Self.askUser) + [Self.stillThere] { clips[t] = await Self.voice(t) }
        guard clips.count > 3 else { throw CallError("Meine Stimme ließ sich nicht laden. Ich habe nicht angerufen.") }
        guard let cable = await CallDevices.loopback(asMicrophone: wire is PhoneWire) else { throw CallError(Self.noCable) }
        mouth = CallMouth(); hearing = CallHearing(); transcriber = CallTranscriber()
        TurnAudio.shared.reset()
        SmartTurn.shared.load()
        try mouth.start(on: cable)
        transcriber.onText = { [weak self] t in
            guard let self, t != self.text else { return }
            self.text = t; self.textAt = Date(); self.partial = t
        }
        await transcriber.start(language: "de-DE", fast: true)
        guard transcriber.available else { throw CallError("Die Spracherkennung ist nicht verfügbar. Ich habe nicht angerufen.") }
        let hearing = hearing, transcriber = transcriber
        try wire?.open { hearing.add($0); transcriber.append($0) }
        if wire is PhoneWire { try await CallDevices.routeInput(to: cable) }
        if over { throw CallError("Abgebrochen, bevor gewählt wurde.") }
    }

    static let noCable = "Mir fehlt ein virtuelles Mikrofon, um in den Anruf zu sprechen. Installiere einmal das kostenlose BlackHole 2ch (existential.audio/blackhole), dann klappt es. Das Audiogerät von Microsoft Teams reicht nicht, macOS lässt es nicht als Mikrofon zu."

    private func finish() async {
        phase = .ending
        let lost = !over && pending != nil && booked == nil
        wire?.hangUp()
        mouth.stop()
        // Erst wenn die Leitung wirklich tot ist, das echte Mikrofon zurück – sonst hörte die Praxis plötzlich den Raum
        var asked = false
        for i in 0..<1200 where wire?.isUp == true {
            if i == 12, !asked { asked = true; note("Bitte leg in der Telefon-App auf.") ; NSSound(named: "Glass")?.play() }
            try? await Task.sleep(for: .milliseconds(250))
        }
        transcriber.stop()
        wire?.close()
        wire = nil
        CallDevices.restoreInput()
        let said = await summary(lost: lost)
        partial = ""
        phase = .idle
        onFinished?(said)
    }

    private func summary(lost: Bool) async -> String {
        guard let start = booked else {
            if lost, let p = pending { return "Bei \(plan.who) war \(CallPlanner.spoken(p)) im Gespräch, aber die Bestätigung fehlt. Ich habe nichts eingetragen, ruf am besten kurz selbst an." }
            return "Anruf bei \(plan.who): kein Termin. " + (result.isEmpty ? "Das Gespräch wurde beendet." : result)
        }
        var s = "Der Termin steht: \(CallPlanner.spoken(start)) bei \(plan.who)."
        if !dryRun {
            do {
                _ = try await CalendarService.shared.createEvent(title: plan.title, start: start, end: start.addingTimeInterval(Double(plan.minutes) * 60), location: plan.who,
                                                                 notes: "Von OSKAR telefonisch vereinbart (\(plan.number))." + (hint.isEmpty ? "" : "\n\(hint)"))
                s += " Er ist in deinem Kalender."
            } catch { s += " In den Kalender eintragen ging nicht: \(error.localizedDescription)" }
        }
        if !hint.isEmpty { s += " Bitte beachten: \(hint)" }
        return s
    }

    // MARK: Der Nutzer greift ein

    /// Antwort auf eine Rückfrage oder ein Hinweis fürs laufende Gespräch.
    func tell(_ message: String) {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty, isActive else { return }
        if case .asking = phase { answer = m } else {
            note("Hinweis von dir: \(m)")
            brain?.learned.append(m)
            notes.append("\(plan.caller) lässt dir ausrichten: \(m)")
        }
    }

    func hangUp() {
        guard isActive, phase != .ending else { return }
        if result.isEmpty { result = "Du hast das Gespräch beendet." }
        over = true
        mouth.hush()
    }

    /// OSKAR wird beendet: auflegen und das echte Mikrofon zurückgeben, sonst bliebe der Mac stumm.
    func quit() {
        guard isActive else { return }
        wire?.hangUp()
        CallDevices.restoreInput()
    }

    /// Der Nutzer spricht selbst weiter: OSKAR schweigt, das echte Mikrofon ist wieder an der Leitung.
    func takeOver() {
        guard isActive, phase != .ending, phase != .preparing else { return }
        phase = .handedOver
        mouth.hush()
        CallDevices.restoreInput()
        note("Du bist dran. OSKAR schweigt und hört nicht mehr mit.")
        transcriber.stop()
    }

    /// Nach dem Übernehmen bleibt OSKAR still, egal was noch ausläuft.
    private func go(_ p: Phase) { if phase != .handedOver { phase = p } }

    private func note(_ s: String) { lines.append(Line(who: .note, text: s)) }

    // MARK: Gespräch

    /// Freie Zeiten der nächsten Wochen und der Tage, nach denen schon gefragt wurde.
    private var overview: String { ([planner.overview(minutes: plan.minutes)] + lookedUp).joined(separator: "\n") }

    private var alive: Bool { !over && phase != .handedOver && wire?.isUp == true }

    private func talk() async {
        let started = Date()
        var silences = 0
        while alive {
            if Date().timeIntervalSince(started) > Self.maxMinutes * 60 { result = "Nach \(Int(Self.maxMinutes)) Minuten habe ich aufgelegt."; break }
            go(.listening)
            let limit: Double = !opened ? 60 : waiting ? 180 : booked != nil ? 5 : 12
            guard let heard = await listen(limit: limit) else {
                guard alive else { break }
                if booked != nil { break }
                silences += 1
                if !opened {
                    result = hearing.peak == 0 ? "Ich konnte die Gegenseite nicht hören. " + CallEar.permissionHint : "Es hat niemand abgenommen."
                    break
                }
                if silences > 2 { result = "Es kam keine Antwort mehr."; break }
                await speak(Self.stillThere)
                continue
            }
            silences = 0; waiting = false
            lines.append(Line(who: .other, text: heard))
            // Ein Mensch nimmt ab → zuerst sagen, wer (und was) da anruft. Ansagen und Menüs beantwortet das Modell.
            if !opened, !Self.isMachine(heard) { opened = true; await speak(plan.opening); continue }
            // Abschied nach der Buchung: auflegen, da gibt es nichts mehr zu überlegen
            if booked != nil, heard.range(of: #"(?i)wieder(hören|sehen|schauen)|tschüss|tschüs|schönen tag|ciao|servus"#, options: .regularExpression) != nil { over = true; break }
            await respond()
        }
        if phase == .handedOver {
            while wire?.isUp == true, !over { try? await Task.sleep(for: .milliseconds(500)) }
            if result.isEmpty { result = "Du hast selbst weitergesprochen." }
        }
    }

    /// Bandansage, Menü oder Warteschleife?
    static func isMachine(_ s: String) -> Bool {
        s.range(of: #"(?i)drücken sie|\btaste\b|bitte warten|warteschleife|nächste[rn]? freie|freie[rn]? mitarbeiter|anrufbeantworter|mailbox|nach dem (signal|ton)|signalton|außerhalb (unserer|der)|nicht erreichbar|sprechzeiten sind"#,
                options: .regularExpression) != nil
    }

    /// Wartet auf einen fertigen Satz der Gegenseite. nil = so lange nichts gehört.
    private func listen(limit: Double) async -> String? {
        let since = Date()
        var turnEnd: Float?, flushed = false
        var judged = hearing.lastVoice
        while alive {
            try? await Task.sleep(for: .milliseconds(40))
            let voice = hearing.lastVoice, quiet = Date().timeIntervalSince(voice)
            // Einmal je Pause: Gehörtes fertig auswerten und das akustische Satzende beurteilen lassen
            if quiet > 0.35, judged != voice {
                judged = voice
                let t0 = Date()
                async let end = SmartTurn.shared.probability()
                flushed = await transcriber.flush()
                turnEnd = await end
                CallBrain.trace?(String(format: "Pause: Satzende %.2f, ausgewertet in %.2f s, bisher „%@“", turnEnd ?? -1, Date().timeIntervalSince(t0), text))
                continue // inzwischen kann weitergesprochen worden sein, also neu messen
            }
            guard !text.isEmpty else {
                if Date().timeIntervalSince(max(since, voice)) > limit || Date().timeIntervalSince(since) > limit * 3 { return nil }
                continue
            }
            let need = turnEnd.map { $0 > 0.7 ? 0.6 : $0 < 0.3 ? 1.2 : 0.9 } ?? 0.9
            if quiet > need, Date().timeIntervalSince(textAt) > (flushed ? 0.15 : 0.4) {
                let heard = text
                CallBrain.trace?(String(format: "fertig: still seit %.2f s", quiet))
                cut()
                return heard
            }
        }
        return nil
    }

    private func cut() { transcriber.cut(); text = ""; partial = "" }

    private func respond() async {
        for _ in 0..<4 {
            guard alive, let move = await think() else { return }   // nil: die Gegenseite redet weiter
            let day = CallPlanner.parse(move.start)
            switch move.action {
            case .sprechen:
                guard !move.say.isEmpty else { notes.append("Bei sprechen darf say nicht leer sein."); continue }
                await speak(move.say); return
            case .nachsehen:
                guard let day else { notes.append("Bei nachsehen fehlt der Tag in start."); continue }
                let line = planner.line(for: day, minutes: plan.minutes)
                if !lookedUp.contains(line) { lookedUp.append(line) }
                notes.append("Kalender nachgesehen: " + line)
            case .zusagen:
                guard let day, move.start.contains(":") else { notes.append("Bei zusagen fehlen Tag oder Uhrzeit in start. Sind sie unklar, frag danach."); continue }
                // Schon vorgelesen: Nur eine Bestätigung der Gegenseite macht ihn fest, noch einmal vorlesen hilft nicht
                if day == pending, !notes.contains(Self.readOut) { notes.append(Self.readOut); continue }
                switch planner.check(day, minutes: plan.minutes) {
                case .free:
                    pending = day; booked = nil
                    await speak("Das passt gut. Ich wiederhole kurz: \(CallPlanner.spoken(day)). Ist das so richtig?")
                    notes.append(Self.readOut)
                    return
                case .busy: notes.append("\(CallPlanner.spoken(day)) geht nicht, da ist \(plan.caller) belegt. " + planner.line(for: day, minutes: plan.minutes) + ". Lehne ab und frag nach einer Alternative.")
                case .past: notes.append("\(CallPlanner.spoken(day)) ist schon vorbei. Vermutlich ist das Datum falsch verstanden, frag nach.")
                }
            case .bestaetigt:
                guard let pending else { notes.append("Es wurde noch kein Termin vorgelesen. Nutze erst zusagen."); continue }
                // Nennt die Bestätigung einen anderen Zeitpunkt, gilt der vorgelesene nicht
                if let day, move.start.contains(":"), day != pending { notes.append("Das ist ein anderer Zeitpunkt als der vorgelesene. Nutze zusagen mit dem neuen."); continue }
                booked = pending; hint = move.detail
                await speak(move.say.isEmpty ? "Vielen Dank, dann ist alles geklärt. Auf Wiederhören." : move.say)
                return
            case .rueckfrage:
                await askCaller(move.detail)
            case .tasten:
                let keys = move.detail.filter { "0123456789*#".contains($0) }
                note("Taste \(keys)")
                for t in CallTones.keys(keys) { await mouth.play(t) }
                return
            case .warten:
                waiting = true; return
            case .auflegen:
                if !move.say.isEmpty, opened { await speak(move.say) }
                result = move.detail
                over = true
                return
            }
        }
        await speak("Entschuldigung, das habe ich nicht ganz verstanden. Können Sie das bitte noch einmal sagen?")
    }

    /// Nächsten Zug holen. Redet die Gegenseite inzwischen weiter, war sie nicht fertig: verwerfen und weiter zuhören.
    private func think() async -> CallMove? {
        guard let brain else { return nil }
        go(.thinking)
        let used = notes
        let task = Task { try await brain.next(lines, notes: used, overview: overview) }
        let done = OnceFlag()
        let watch = Task { @MainActor in
            let t0 = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                if !self.alive || AppModel.novelWords(self.text, spoken: "") >= 2 { if done.claim() { task.cancel() }; return }
                if self.opened, Date().timeIntervalSince(t0) > 2.5, Date().timeIntervalSince(self.lastFiller) > 20 {
                    self.lastFiller = Date()
                    await self.speak(Self.moment)
                    self.go(.thinking)
                }
            }
        }
        defer { watch.cancel() }
        do {
            let move = try await task.value
            // Ein angefangenes „Einen kleinen Moment“ nicht übersprechen
            while speaking { try? await Task.sleep(for: .milliseconds(40)) }
            guard done.claim() else { return nil }
            notes.removeAll { used.contains($0) }
            SpotifyService.log("Anruf: Zug \(move.action.rawValue)")
            return move
        } catch {
            guard done.claim() else { return nil }
            result = "Mitten im Gespräch war kein Modell mehr erreichbar."
            await speak("Entschuldigung, ich habe gerade technische Schwierigkeiten. \(plan.caller) meldet sich noch einmal selbst. Auf Wiederhören.")
            over = true
            return nil
        }
    }

    private func askCaller(_ question: String) async {
        await speak(Self.askUser)
        go(.asking(question))
        answer = nil
        NSSound(named: "Glass")?.play()
        NSApp.requestUserAttention(.criticalRequest)
        let since = Date()
        while alive, answer == nil, Date().timeIntervalSince(since) < 45 {
            try? await Task.sleep(for: .milliseconds(100))
            if Date().timeIntervalSince(since) > 20, Date().timeIntervalSince(lastFiller) > 20 { lastFiller = Date(); await speak(Self.moment); go(.asking(question)) }
        }
        if let a = answer {
            note("Deine Antwort: \(a)")
            brain?.learned.append("\(question) \(a)")
            notes.append("Antwort von \(plan.caller) auf „\(question)“: \(a)")
        } else {
            notes.append("\(plan.caller) ist gerade nicht erreichbar, die Frage „\(question)“ bleibt offen. Sag das ehrlich und frag, ob es auch ohne geht.")
        }
        answer = nil
    }

    // MARK: Sprechen

    @ObservationIgnored private var speaking = false

    /// Satz für Satz; der nächste wird berechnet, während der vorige läuft. Fällt die Gegenseite ins Wort, hört OSKAR auf –
    /// in der Mitschrift steht nur, was wirklich gesagt wurde.
    private func speak(_ what: String) async {
        let parts = Self.sentences(what)
        guard !parts.isEmpty else { return }
        while speaking { try? await Task.sleep(for: .milliseconds(40)) }
        speaking = true
        defer { speaking = false }
        go(.speaking)
        cut()
        var line = Line(who: .oskar, text: "")
        var next: Task<AVAudioPCMBuffer?, Never>? = Task { await self.clip(parts[0]) }
        for (i, p) in parts.enumerated() {
            let buf = await next?.value
            next = i + 1 < parts.count ? Task { await self.clip(parts[i + 1]) } : nil
            guard alive, let buf else { continue }
            var interrupted = false
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(60))
                    if !self.alive || AppModel.isBargeIn(self.text, spoken: what) { interrupted = true; self.mouth.hush(); return }
                }
            }
            await mouth.play(buf)
            watch.cancel()
            line.text += (line.text.isEmpty ? "" : " ") + p + (interrupted ? " …" : "")
            if let n = lines.firstIndex(where: { $0.id == line.id }) { lines[n] = line } else { lines.append(line) }
            if interrupted { return }
        }
        // Nur zustimmend gebrummt („mhm“), während OSKAR sprach → keine Antwort darauf
        if !text.isEmpty, AppModel.novelWords(text, spoken: what) == 0, hearing.lastVoice.timeIntervalSinceNow < -1 { cut() }
    }

    private func clip(_ s: String) async -> AVAudioPCMBuffer? {
        if let c = clips[s] { return c }
        return await Self.voice(s)
    }

    /// Am Telefon nie die geklonte Stimme: Sie braucht zu lange, und am anderen Ende soll niemand eine echte Person vermuten.
    private static func voice(_ s: String) async -> AVAudioPCMBuffer? {
        if CloneVoice.voice(for: Personas.activeVoiceID) == nil { return await SpeechOutput.shared.synthesize(s, emotion: nil, language: "de-DE") }
        if ThorstenVoice.isAvailable, let b = await ThorstenVoice.shared.synthesize(s, speed: 1) { return SpeechOutput.convert(b) }
        return await SpeechOutput.shared.renderApple(s, emotion: nil, language: "de-DE")
    }

    static func sentences(_ s: String) -> [String] {
        // „8. Januar“ und „Dr. Müller“ sind keine Satzenden
        s.replacingOccurrences(of: #"(?<![\d.]|\bDr|\bNr|\bSt|\bProf)([.!?])\s+(?=[A-ZÄÖÜ])"#, with: "$1\n", options: .regularExpression)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Echter Anruf über die Telefon-App des Macs (läuft über das iPhone in der Nähe).
@MainActor
final class PhoneWire: CallWire {
    private let ear = CallEar()
    /// Wer schon vorher ein Mikrofon benutzt hat, ist nicht der Anruf.
    private var before: Set<pid_t> = []
    private var line: Set<pid_t> = []
    private var seenAt = Date.distantPast
    private var polledAt = Date.distantPast

    func open(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        try ear.start(onBuffer: onBuffer)
        before = CallDevices.recordingProcesses()
    }

    func dial(_ number: String, while wanted: () -> Bool) async -> Bool {
        guard let url = URL(string: "tel:" + number) else { return false }
        // Ausdrücklich Apples App: „tel:“ kann auch auf Teams & Co. zeigen
        let app = ["com.apple.mobilephone", "com.apple.FaceTime"].compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
        guard let app, (try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())) != nil else { return false }
        for _ in 0..<360 {   // 90 s: macOS fragt vor dem Wählen selbst noch einmal
            try? await Task.sleep(for: .milliseconds(250))
            line = CallDevices.recordingProcesses().subtracting(before)
            if !line.isEmpty { seenAt = Date(); return true }
            if !wanted() { return false }
        }
        return false
    }

    /// Kurze Aussetzer (Gerätewechsel) sind noch kein Auflegen.
    var isUp: Bool {
        if Date().timeIntervalSince(polledAt) > 0.4 {
            polledAt = Date()
            if !CallDevices.recordingProcesses().isDisjoint(with: line) { seenAt = Date() }
        }
        return Date().timeIntervalSince(seenAt) < 2
    }

    /// Auflegen über die Bedienungshilfen. Klappt das nicht, bittet `CallSession` den Nutzer darum.
    func hangUp() {
        guard isUp else { return }
        for id in ["com.apple.mobilephone", "com.apple.FaceTime", "com.apple.notificationcenterui"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where Self.pressEnd(AXUIElementCreateApplication(app.processIdentifier), 0) { return }
        }
    }

    private static func pressEnd(_ e: AXUIElement, _ depth: Int) -> Bool {
        func get(_ n: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
        if get(kAXRoleAttribute) as? String == kAXButtonRole {
            let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap { get($0) as? String }.joined(separator: " ")
            if label.range(of: #"(?i)\b(auflegen|anruf beenden|beenden|end call|hang up|end)\b"#, options: .regularExpression) != nil {
                return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
            }
        }
        guard depth < 14, let kids = get(kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return kids.contains { pressEnd($0, depth + 1) }
    }

    func close() { ear.stop() }
}
#endif
