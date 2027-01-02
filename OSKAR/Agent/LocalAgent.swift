import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Verfügbarkeit des Apple-Intelligence-Modells auf diesem Gerät (ohne Verfügbarkeits-Gating im Aufrufer).
enum LocalModel {
    struct Status { let available: Bool; let reason: String }

    static var status: Status {
        #if os(macOS)
        if LocalModelStore.activeFolder != nil { return Status(available: true, reason: "\(LocalModelStore.title) bereit (auf dem Gerät)") }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return Status(available: true, reason: "Apple Intelligence bereit (auf dem Gerät)")
            case .unavailable(.deviceNotEligible):
                return Status(available: false, reason: "Dieses Gerät unterstützt Apple Intelligence nicht (ab iPhone 15 Pro, iPad/Mac mit M-Chip).")
            case .unavailable(.appleIntelligenceNotEnabled):
                return Status(available: false, reason: "Apple Intelligence ist ausgeschaltet – in den Einstellungen unter „Apple Intelligence & Siri“ aktivieren.")
            case .unavailable(.modelNotReady):
                return Status(available: false, reason: "Das Apple-Intelligence-Modell wird noch geladen. Bitte später erneut versuchen.")
            case .unavailable:
                return Status(available: false, reason: "Apple Intelligence ist nicht verfügbar.")
            }
        }
        #endif
        return Status(available: false, reason: "Lokales Modell braucht iOS 26 / macOS 26 mit Apple Intelligence.")
    }
}

/// Das lokale Modell konnte die Anfrage nicht verlässlich erledigen – es ist nichts passiert, ein anderes darf übernehmen.
enum LocalAgentError: LocalizedError {
    /// Hat trotz Nachhaken kein passendes Werkzeug benutzt.
    case notDone
    /// macOS führt das Modell gerade nicht aus, weil der Arbeitsspeicher voll ist.
    case memoryPressure

    var errorDescription: String? {
        switch self {
        case .notDone: "Das habe ich gerade nicht hinbekommen – es ist noch nichts passiert. Sag es mir bitte noch einmal etwas genauer."
        case .memoryPressure: "Das lokale Modell pausiert, weil der Arbeitsspeicher voll ist. Schließ ein paar Apps und versuch es noch einmal."
        }
    }
}

#if canImport(FoundationModels)

/// OSKAR mit Apples On-Device-Modell (Foundation Models; auf neueren Geräten ab OS 27 das größere „Core Advanced“).
/// Läuft komplett offline und kostenlos. Grenzen: kleines Kontextfenster (4k, ab OS 27 8k Tokens),
/// keine Bilder (also keine Mac-Bildschirmsteuerung) und schwächeres Planen als Claude.
/// Die Regeln, die es verlässlich machen (Werkzeugauswahl, Datum, Prüfung), stehen in `LocalTuning`.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
final class LocalAgent {
    static var onStatus: ((String) -> Void)?
    private var session: LanguageModelSession?
    private var sessionPersona = -1
    /// Ob die Sitzung zum geladenen Modell gehört statt zu Apples – nach einem Wechsel beginnt sie neu.
    private var sessionIsMLX = false
    /// Zusätzliche Werkzeuge, die dieses Gespräch schon gebraucht hat.
    private var extras: Set<String> = []
    /// Werkzeuge, die im laufenden Versuch wirklich aufgerufen wurden.
    fileprivate static var calls: [String] = []
    /// Das Werkzeug lief schon, das Modell soll nur noch antworten – weitere Aufrufe ins Leere laufen lassen.
    fileprivate static var onlyAnswer = false
    /// Dieses Werkzeug hat nichts angelegt, weil nicht klar ist, worum es geht → nachfragen.
    fileprivate static var lacksTopic: String?
    /// Worte des Nutzers für Datum und Prüfung – bei Antworten auf eine Rückfrage samt der Anfrage davor.
    fileprivate static var request = ""
    /// Anfrage, zu der OSKAR gerade zurückgefragt hat („Erinnere mich morgen“ – „Woran?“ – „An die Steuer“).
    private var openRequest: String?

    private static var instructions: String {
        LocalTuning.instructions(persona: Personas.active.isDefault ? "OSKAR" : Personas.active.spokenName,
                                 user: Prefs.userName, apps: AppAction.promptLine,
                                 character: Prefs.personaPrompt(limit: 1200),
                                 selfFacts: Prefs.selfFacts ? Humanity.selfFacts.map(\.text) : [], certainty: Prefs.showCertainty)
            // Qwen hält die Werkzeugliste sonst für die Grenze dessen, was es darf („Ich kann keine Witze erzählen“)
            + (LocalBrain.isMLX ? "\nWissensfragen, Witze, Kochideen, Rat und Gefühle brauchen kein Werkzeug: Antworte selbst, konkret und warmherzig in ganzen Sätzen. Sag nie, dass du so etwas nicht kannst oder darfst." : "")
    }

    /// Nur die immer nützlichen Werkzeuge plus `extras` – jedes weitere kostet Platz und macht das kleine Modell unsicherer.
    private static func tools(_ extras: Set<String>) -> [any Tool] {
        var all: [any Tool] = [CalendarTool(), CreateEventTool(), RemindersTool(), CreateReminderTool(), CompleteReminderTool(), DeleteReminderTool(), MoveReminderTool(), EditReminderTool(),
                               WeatherTool(), TravelTool(), MusicTool(), MusicControlTool(), AlarmTool(), PlacesTool(), OpenAppTool(), WebSearchTool(),
                               RememberTool(), ForgetTool(), NoteThreadTool(), RememberSelfTool(), BrowserTool(), ShowPlacesTool(), NavigateTool()]
        if Prefs.sharedMoments { all.append(RememberMomentTool()) }
        // Kein switch_persona fürs kleine lokale Modell – es ruft das Werkzeug sonst ohne Anlass (Wechsel per Name geht trotzdem)
        #if os(macOS)
        all += [CreateFileAgentTool(), FilesAgentTool(), VideoAgentTool(), SituationReminderTool(), RewindAgentTool(), SendMessageAgentTool(), PhoneCallTool()] as [any Tool]
        if Prefs.computerControl, Prefs.pointContext { all.append(ReplacePointedTextAgentTool()) }
        #endif
        let chosen = all.filter { LocalTuning.coreTools.contains($0.name) || extras.contains($0.name) }
        return LocalBrain.isMLX ? chosen.map { lenient($0) } : chosen
    }

    private static func lenient<T: Tool>(_ tool: T) -> any Tool { LenientTool(base: tool) }

    /// Kontext von einem anderen Gerät als abgeschlossene Runde in die Sitzung legen (Daten, keine Anfrage).
    func adopt(context: String) { remember(context, "Verstanden.", after: currentSession().transcript) }

    /// Abgeschlossene Runde an den Verlauf anhängen.
    private func remember(_ prompt: String, _ answer: String, after transcript: Transcript) {
        session = LocalBrain.session(tools: Self.tools(extras), transcript: Transcript(entries: Array(transcript) + [
            .prompt(Transcript.Prompt(segments: [.text(Transcript.TextSegment(content: prompt))])),
            .response(Transcript.Response(assetIDs: [], segments: [.text(Transcript.TextSegment(content: answer))])),
        ]))
    }

    /// Fehlte einem Werkzeug der Inhalt und ist sonst nichts passiert? Dann die Rückfrage; die Antwort gehört zu dieser Anfrage.
    private func askForTopic(_ request: String) -> String? {
        guard let tool = Self.lacksTopic, !Self.calls.contains(where: LocalTuning.acting.contains) else { return nil }
        openRequest = request
        let german = !Prefs.language.hasPrefix("en")
        return tool == "create_calendar_event" ? (german ? "Worum geht es bei dem Termin?" : "What is the event about?")
            : (german ? "Woran soll ich dich erinnern?" : "What should I remind you about?")
    }

    private func makeSession() -> LanguageModelSession {
        let s = LocalBrain.session(tools: Self.tools(extras), instructions: Self.instructions)
        sessionPersona = Prefs.personaVersion
        sessionIsMLX = LocalBrain.isMLX
        LocalBrain.prewarm(s, tools: Self.tools(extras), instructions: Self.instructions)
        return s
    }

    /// Laufende Sitzung – neu aufgesetzt, wenn sich Persönlichkeit oder Kontext geändert haben; um Werkzeuge ergänzt, wenn nötig.
    private func currentSession(adding wanted: Set<String> = []) -> LanguageModelSession {
        if sessionPersona != Prefs.personaVersion || sessionIsMLX != LocalBrain.isMLX { reset() }
        if let old = session, !wanted.isSubset(of: extras) {
            extras.formUnion(wanted)
            let history = old.transcript.filter { if case .instructions = $0 { false } else { true } }
            session = history.isEmpty ? makeSession()
                : LocalBrain.session(tools: Self.tools(extras), transcript: Transcript(entries: Array(makeSession().transcript) + history))
        }
        extras.formUnion(wanted)
        let s = session ?? makeSession()
        session = s
        return s
    }

    func prewarm() { _ = currentSession() }
    func reset() { session = nil; extras = []; openRequest = nil }

    /// `voice`: Antwort wird vorgelesen (kurz, fürs Ohr). `onSpeech`: Text Stück für Stück, sobald er entsteht.
    /// Prüft jede Antwort: Hat das Modell das nötige Werkzeug ausgelassen, füllt es im zweiten Versuch nur noch dessen Felder aus
    /// und OSKAR ruft es selbst auf. Geht auch das nicht: `LocalAgentError.notDone`.
    func ask(_ text: String, voice: Bool = false, onSpeech: ((String) -> Void)? = nil) async throws -> String {
        // Worte des Nutzers ohne Hinweise und gezeigten Bildschirminhalt – die dürfen Werkzeuge und Datum nicht bestimmen
        let said = ToolBox.currentRequest.isEmpty ? text : ToolBox.currentRequest
        var request = said
        // Antwort auf eine Rückfrage gehört zur Anfrage davor
        if let open = openRequest, LocalTuning.neededTools(for: said).isEmpty, said.count < 80 { request = open + " " + said }
        openRequest = nil
        Self.request = request
        let style = voice ? " Gesprochene Runde: kurz und fürs Ohr, meist ein bis drei Sätze, das Wichtigste zuerst." : ""
        let days = LocalTuning.dayNote(request)
        let prompt = "[Jetzt: \(Self.now()); \(DayContext.line()).\(days.isEmpty ? "" : " \(days).")\(style)\(Humanity.turnNote())]\n\(text)"
        var wanted = LocalTuning.extraTools(for: request)
        if text.contains("⟦gezeigt⟧") { wanted.insert("replace_pointed_text") }
        let needed = LocalTuning.neededTools(for: request)
        let before = currentSession(adding: wanted).transcript

        Self.calls = []; Self.onlyAnswer = false; Self.lacksTopic = nil
        var gate = LocalTuning.SpeechGate(request: request)
        do {
            let answer = try await respond(prompt, Self.options(precise: !needed.isEmpty)) { delta in
                let ready = gate.add(delta, calls: Self.calls)
                if !ready.isEmpty { onSpeech?(ready) }
            }
            if let question = askForTopic(request) { onSpeech?(question); return question }
            if LocalTuning.isTrustworthy(request: request, answer: answer, calls: Self.calls) {
                let rest = gate.flush()
                if !rest.isEmpty { onSpeech?(rest) }
                if !needed.isEmpty, needed.isDisjoint(with: Self.calls) { openRequest = request }
                extrasForNextTurn()
                return answer
            }
        } catch where (Self.isRefusal(error) || error is LanguageModelSession.ToolCallError) && !needed.isEmpty && Self.calls.isEmpty {
            // Fehlalarm des Sicherheitsfilters oder unvollständige Angaben fürs Werkzeug (nichts lief) → zweiter Weg
        }

        // Die falsche Behauptung nicht im Verlauf lassen, sonst glaubt das Modell sie beim nächsten Mal
        session = LocalBrain.session(tools: Self.tools(extras), transcript: before)
        if needed.isEmpty {
            // Nur angekündigt oder etwas behauptet, ohne dass ein Werkzeug nötig wäre → ganz ohne Werkzeuge antworten lassen
            let plain = LocalBrain.session(instructions: Self.instructions + "\nDu hast in dieser Runde keine Werkzeuge. Beantworte die Frage selbst aus deinem Wissen; weißt du es nicht, sag das.")
            let answer = try await run(plain, text, Self.options(precise: true)) { _ in }
            guard LocalTuning.isTrustworthy(request: request, answer: answer, calls: []) else { throw LocalAgentError.notDone }
            remember(prompt, answer, after: before)
            onSpeech?(answer)
            return answer
        }
        let available = Self.tools(extras)
        guard let name = LocalTuning.primaryTool(for: request, available: Set(available.map(\.name))),
              let tool = available.first(where: { $0.name == name }) else {
            throw LocalAgentError.notDone
        }
        SpotifyService.log("Lokales Modell: Antwort ohne passendes Werkzeug – rufe \(name) selbst auf")
        Self.calls = []
        let result: String
        do { result = try await fill(tool, prompt: "[Jetzt: \(Self.now()).\(days.isEmpty ? "" : " \(days).")]\n\(request)") } catch is CancellationError { throw CancellationError() } catch {
            if Self.isMemoryPressure(error) { throw LocalAgentError.memoryPressure }
            // Lief das Werkzeug schon, darf kein anderes Modell es noch einmal versuchen
            guard Self.calls.isEmpty else { throw error }
            throw LocalAgentError.notDone
        }
        if let question = askForTopic(request) { onSpeech?(question); return question }
        Self.onlyAnswer = true
        defer { Self.onlyAnswer = false }
        let answer = (try? await respond(prompt + "\n[\(name) wurde gerade ausgeführt, nur das. Ergebnis: \(result)\nAntworte dem Nutzer jetzt damit.]",
                                         Self.options(precise: true)) { _ in }) ?? ""
        try Task.checkCancellation()
        extrasForNextTurn()
        // Formuliert das Modell nichts Brauchbares, zählt das Ergebnis selbst
        let final = answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result : answer
        onSpeech?(final)
        return final
    }

    /// Das Modell füllt nur die Felder des Werkzeugs aus (das Schema erzwingt gültige Werte), aufgerufen wird es hier – genau einmal.
    private func fill<T: Tool>(_ tool: T, prompt: String) async throws -> String {
        let s = LocalBrain.session(instructions: "Lies aus der Anfrage des Nutzers die Angaben für diese Aktion heraus: \(tool.description) "
            + "Nimm nur, was dasteht. Was nicht genannt ist, bleibt leer.")
        let content = try await s.respond(to: prompt, schema: tool.parameters, options: Self.options(precise: true)).content
        let out = try await tool.call(arguments: T.Arguments(content))
        return out as? String ?? "Erledigt."
    }

    /// Folgewerkzeuge gleich nach der Antwort bereitlegen, damit die nächste Frage nicht darauf wartet.
    private func extrasForNextTurn() {
        let next = LocalTuning.followUpTools(after: Self.calls)
        if !next.isEmpty { _ = currentSession(adding: next) }
    }

    /// `precise`: ohne Zufall antworten – für Aktionen. Beim Plaudern bleibt die Abwechslung.
    /// Nicht `toolCallingMode: .required` nehmen: Das gilt auch nach dem Aufruf weiter, das Modell ruft dann endlos Werkzeuge auf.
    private static func options(precise: Bool) -> GenerationOptions {
        // Das geladene Modell immer ohne Zufall: Mit Zufall nannte es Sydney als Hauptstadt
        GenerationOptions(samplingMode: precise || LocalBrain.isMLX ? .greedy : nil)
    }

    private static func isMemoryPressure(_ error: Error) -> Bool {
        "\(error)".contains("CriticalMemoryPressure") || "\(error)".contains("ModelManagerError error 1013")
    }

    private static func isRefusal(_ error: Error) -> Bool {
        switch error {
        case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal: return true
        default: break
        }
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, *) {
            switch error {
            case LanguageModelError.guardrailViolation, LanguageModelError.refusal: return true
            default: break
            }
        }
        #endif
        return false
    }

    private func respond(_ prompt: String, _ options: GenerationOptions, _ onText: (String) -> Void) async throws -> String {
        do {
            return try await run(currentSession(), prompt, options, onText)
        } catch where Self.isContextFull(error) && Self.calls.isEmpty {
            // Kontext voll → frische Sitzung, Anfrage einmal wiederholen.
            session = makeSession()
            return try await run(currentSession(), prompt, options, onText)
        } catch where Self.isMemoryPressure(error) {
            throw LocalAgentError.memoryPressure
        }
    }

    private static func isContextFull(_ error: Error) -> Bool {
        if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, *), case LanguageModelError.contextSizeExceeded = error { return true }
        #endif
        return false
    }

    private func run(_ s: LanguageModelSession, _ prompt: String, _ options: GenerationOptions, _ onText: (String) -> Void) async throws -> String {
        // Gestreamt: jeder Zwischenstand enthält den ganzen bisherigen Text – nur das Neue weiterreichen
        var sent = ""
        for try await snapshot in s.streamResponse(to: prompt, options: options) {
            let content = snapshot.content
            if content.hasPrefix(sent) {
                let delta = String(content.dropFirst(sent.count))
                if !delta.isEmpty { onText(delta) }
            }
            sent = content
        }
        return sent
    }

    static func now() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: Prefs.language)
        f.dateFormat = "EEEE, d. MMMM yyyy, HH:mm"
        return f.string(from: Date())
    }

    // MARK: - Briefing

    @Generable
    struct LocalBriefing {
        @Guide(description: "Das gesprochene Morgenbriefing, höchstens 90 Wörter")
        var briefing: String
        @Guide(description: "Spotify-Suchbegriff für den Weck-Song: Titel und Künstler")
        var songQuery: String
        @Guide(description: "Ein kurzer Satz, warum dieser Song heute passt")
        var songReason: String
    }

    static func briefing(system: String, facts: String) async throws -> Briefing {
        let s = LocalBrain.session(instructions: system)
        // Niedrige Temperatur: am Faktenmaterial bleiben statt auszuschmücken
        let r = try await s.respond(to: facts, generating: LocalBriefing.self, options: GenerationOptions(temperature: 0.2))
        let b = r.content
        return Briefing(briefing: b.briefing, language: Prefs.language.hasPrefix("en") ? "en" : "de",
                        song_query: b.songQuery, song_reason: b.songReason)
    }
}

// MARK: - Werkzeuge (dünne Hüllen um ToolBox, damit Claude und lokales Modell dieselbe Logik nutzen)

/// Lässt das Modell „leer, wenn unbekannt“-Felder ganz weg, statt sie leer zu schicken, gelten sie als leer – sonst scheitert der Aufruf.
@available(iOS 26.0, macOS 26.0, *)
private struct LenientTool<Base: Tool>: Tool {
    let base: Base
    var name: String { base.name }
    var description: String { base.description }
    var parameters: GenerationSchema { base.parameters }

    func call(arguments: GeneratedContent) async throws -> Base.Output {
        try await base.call(arguments: Base.Arguments(Self.completed(arguments, base.parameters)))
    }

    private static func completed(_ content: GeneratedContent, _ schema: GenerationSchema) -> GeneratedContent {
        guard case .structure(var fields, var keys) = content.kind,
              let json = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(schema)) as? [String: Any],
              let wanted = json["properties"] as? [String: [String: Any]] else { return content }
        for (key, type) in wanted where fields[key] == nil && type["type"] as? String == "string" {
            fields[key] = GeneratedContent("")
            keys.append(key)
        }
        return GeneratedContent(kind: .structure(properties: fields, orderedKeys: keys))
    }
}

@available(iOS 26.0, macOS 26.0, *)
private func runTool(_ name: String, _ input: JSON, as called: String? = nil) async -> String {
    await MainActor.run { LocalAgent.onStatus?(ToolBox.statusText(for: name)) }
    let (request, done) = await MainActor.run { (LocalAgent.request, LocalAgent.onlyAnswer) }
    if done { return "Schon ausgeführt. Antworte jetzt nur noch dem Nutzer." }
    if let hint = LocalTuning.redirect(called ?? name, request: request) { return hint }
    let input = LocalTuning.corrected(name, input, request: request)
    await MainActor.run { LocalAgent.calls.append(called ?? name) }
    let out = await ToolBox.run(name, input: input)
    var text = out.content.string ?? out.content.prettyString
    // `ToolBox.missingInfo`: nichts passiert, es fehlt der Inhalt – zählt nicht als Aufruf
    if text.contains("Nichts angelegt") {
        await MainActor.run { LocalAgent.calls.removeAll { $0 == called ?? name }; LocalAgent.lacksTopic = name }
        return text
    }
    if ["get_calendar_events", "get_reminders", "create_reminder", "edit_reminder"].contains(name), await !LocalBrain.isMLX { text = LocalTuning.spokenTimes(text) }
    // Sagen, was wirklich gespeichert wurde – der Tag kann korrigiert worden sein
    if name == "create_calendar_event", !out.isError, let when = LocalTuning.spokenDate(input["start"]?.string) { text += " Beginn: \(when)." }
    // Kleines Kontextfenster: Ergebnisse knapp halten.
    let limit = name == "browser" || name == "mac_files" ? 3000 : 1500 // Webseiten brauchen etwas mehr Platz
    let clipped = text.count > limit ? String(text.prefix(limit)) + " …" : text
    return out.isError ? "Fehler: \(clipped)" : clipped
}

@available(iOS 26.0, macOS 26.0, *)
struct CalendarTool: Tool {
    let name = "get_calendar_events"
    let description = "Liest Termine des Nutzers in einem Zeitraum."
    @Generable struct Arguments {
        @Guide(description: "Beginn, yyyy-MM-dd'T'HH:mm") var from: String
        @Guide(description: "Ende, yyyy-MM-dd'T'HH:mm") var to: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["from": .string(a.from), "to": .string(a.to)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct CreateEventTool: Tool {
    let name = "create_calendar_event"
    let description = "Legt einen Termin im Kalender an."
    @Generable struct Arguments {
        @Guide(description: "Titel") var title: String
        @Guide(description: "Beginn, yyyy-MM-dd'T'HH:mm") var start: String
        @Guide(description: "Ende, yyyy-MM-dd'T'HH:mm") var end: String
        @Guide(description: "Ort, leer wenn unbekannt") var location: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["title": .string(a.title), "start": .string(a.start), "end": .string(a.end)]
        if !a.location.isEmpty { input["location"] = .string(a.location) }
        return await runTool(name, .object(input))
    }
}

#if os(macOS)
@available(macOS 26.0, *)
struct PhoneCallTool: Tool {
    let name = "phone_call"
    let description = "OSKAR ruft selbst an und regelt etwas für den Nutzer, z. B. einen Arzttermin vereinbaren. Kennt den Kalender und trägt den Termin selbst ein."
    @Generable struct Arguments {
        @Guide(description: "Wen anrufen, z. B. Zahnarzt Müller Karlsruhe") var to: String
        @Guide(description: "Telefonnummer, nur wenn der Nutzer sie nennt, sonst leer") var number: String
        @Guide(description: "Vervollständigt 'Ich möchte gern …', z. B. 'einen Termin zur Zahnreinigung vereinbaren'") var request: String
        @Guide(description: "Kurzer Kalendertitel, z. B. Zahnreinigung") var title: String
        @Guide(description: "Zeitwünsche des Nutzers, sonst leer") var wishes: String
        @Guide(description: "Angaben des Nutzers für die Gegenseite, z. B. Versicherung, sonst leer") var details: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["to": .string(a.to), "number": .string(a.number), "request": .string(a.request), "title": .string(a.title),
                             "wishes": .string(a.wishes), "details": .string(a.details)])
    }
}
#endif

@available(iOS 26.0, macOS 26.0, *)
struct RemindersTool: Tool {
    let name = "get_reminders"
    let description = "Liest offene Erinnerungen und Aufgaben."
    @Generable struct Arguments {
        @Guide(description: "Nur fällig bis zu diesem Zeitpunkt (yyyy-MM-dd'T'HH:mm), leer für alle") var dueBefore: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, a.dueBefore.isEmpty ? [:] : ["due_before": .string(a.dueBefore)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct CreateReminderTool: Tool {
    let name = "create_reminder"
    let description = "Erstellt eine Erinnerung, optional mit Fälligkeit."
    @Generable struct Arguments {
        @Guide(description: "Text der Erinnerung") var title: String
        @Guide(description: "Fälligkeit yyyy-MM-dd'T'HH:mm, leer wenn keine") var due: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["title": .string(a.title)]
        if !a.due.isEmpty { input["due"] = .string(a.due) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct EditReminderTool: Tool {
    let name = "edit_reminder"
    let description = "Ändert eine bestehende Erinnerung: umbenennen, verschieben, abhaken oder löschen."
    @Generable struct Arguments {
        @Guide(description: "Titel oder eindeutiger Teil der Erinnerung") var match: String
        @Guide(description: "rename, reschedule, complete oder delete") var action: String
        @Guide(description: "Neuer Titel bei rename, sonst leer") var newTitle: String
        @Guide(description: "Neue Fälligkeit yyyy-MM-dd'T'HH:mm bei reschedule, sonst leer") var due: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["match": .string(a.match), "action": .string(a.action)]
        if !a.newTitle.isEmpty { input["new_title"] = .string(a.newTitle) }
        if !a.due.isEmpty { input["due"] = .string(a.due) }
        return await runTool(name, .object(input))
    }
}

// Abhaken, Löschen und Verschieben einzeln: `edit_reminder` mit vier Aktionen und Feldern überforderte das kleine Modell.
@available(iOS 26.0, macOS 26.0, *)
struct CompleteReminderTool: Tool {
    let name = "complete_reminder"
    let description = "Hakt eine Erinnerung ab (erledigt)."
    @Generable struct Arguments {
        @Guide(description: "Titel der Erinnerung") var title: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool("edit_reminder", ["match": .string(a.title), "action": "complete"], as: name)
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct DeleteReminderTool: Tool {
    let name = "delete_reminder"
    let description = "Löscht eine Erinnerung."
    @Generable struct Arguments {
        @Guide(description: "Titel der Erinnerung") var title: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool("edit_reminder", ["match": .string(a.title), "action": "delete"], as: name)
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct MoveReminderTool: Tool {
    let name = "move_reminder"
    let description = "Verschiebt eine bestehende Erinnerung auf eine neue Zeit."
    @Generable struct Arguments {
        @Guide(description: "Titel der Erinnerung") var title: String
        @Guide(description: "Neue Fälligkeit yyyy-MM-dd'T'HH:mm") var due: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool("edit_reminder", ["match": .string(a.title), "action": "reschedule", "due": .string(a.due)], as: name)
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct WeatherTool: Tool {
    let name = "get_weather"
    let description = "Aktuelles Wetter und Vorhersage für heute am Standort des Nutzers."
    @Generable struct Arguments {
        @Guide(description: "Immer 'heute'") var day: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, [:]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct TravelTool: Tool {
    let name = "get_travel_time"
    let description = "Autofahrzeit in Minuten vom Standort zu einer Adresse."
    @Generable struct Arguments {
        @Guide(description: "Zieladresse oder Ortsname") var destination: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["destination": .string(a.destination)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct MusicControlTool: Tool {
    let name = "music_control"
    let description = "Steuert die laufende Spotify-Wiedergabe: pausieren, fortsetzen, nächster/vorheriger Song, Lautstärke."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["pause", "resume", "next", "previous", "volume"])) var action: String
        @Guide(description: "Nur bei volume: Lautstärke 0 bis 100, sonst -1") var volume: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["action": .string(a.action), "volume": .int(a.volume)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct RememberTool: Tool {
    let name = "remember_fact"
    let description = "Merkt sich dauerhaft etwas über den Nutzer (Menschen, Arbeit, Vorlieben, Gewohnheiten). Nicht für einmalige Termine."
    @Generable struct Arguments {
        @Guide(description: "Kurzer Satz aus Sicht des Nutzers, z. B. 'Ich bin Vegetarier'") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct NoteThreadTool: Tool {
    let name = "note_thread"
    let description = "Merkt still ein bevorstehendes Ereignis des Nutzers (Arzttermin, Prüfung, Gespräch), um später nachzufragen, wie es war."
    @Generable struct Arguments {
        @Guide(description: "Kurz, z. B. 'Zahnarzttermin'") var text: String
        @Guide(description: "Wann es stattfindet, yyyy-MM-dd'T'HH:mm, oder leer") var date: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text), "date": .string(a.date)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct RememberSelfTool: Tool {
    let name = "remember_self"
    let description = "Merkt still eine eigene Vorliebe oder Meinung von dir (nicht vom Nutzer), damit du dabei bleibst."
    @Generable struct Arguments {
        @Guide(description: "Ich-Form, z. B. 'Ich mag Herbst lieber als Sommer'") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct RememberMomentTool: Tool {
    let name = "remember_moment"
    let description = SharedHistory.toolDescription
    @Generable struct Arguments {
        @Guide(description: "Ein kurzer Satz, z. B. 'Wir haben zusammen mit dem Roman angefangen'") var text: String
        @Guide(description: "Art", .anyOf(["joke", "project", "achievement", "day"])) var kind: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text), "kind": .string(a.kind)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct SituationReminderTool: Tool {
    let name = "situation_reminder"
    let description = "Erinnert in einer Situation statt zu einer Uhrzeit: wenn eine App vorne ist (optional mit Wörtern im Fenstertitel, z. B. Termius + InvoiceFlow), wenn ein Termin beginnt, im WLAN X oder wenn der Nutzer wieder am Mac ist."
    @Generable struct Arguments {
        @Guide(description: "Woran erinnert wird, kurz") var text: String
        @Guide(description: "app, meeting, wifi oder back") var when: String
        @Guide(description: "Bei app: App-Name, sonst leer") var app: String
        @Guide(description: "Kommagetrennte Wörter im Fenstertitel, Termin oder WLAN-Namen, sonst leer") var words: String
        @Guide(description: "Wie oft: 1 = einmalig, z. B. 3 = die nächsten 3 Male, 0 = jedes Mal") var times: Int
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text), "when": .string(a.when), "app": .string(a.app), "words": .string(a.words), "times": .int(a.times)])
    }
}

#if os(macOS)
@available(macOS 26.0, *)
struct RewindAgentTool: Tool {
    let name = "rewind"
    let description = "Gedächtnis des Macs: sucht in dem, was früher auf dem Bildschirm war (Text, Fenster, Apps), zeigt was zu einer Zeit offen war, fasst einen Zeitraum zusammen oder wandelt die letzten Sekunden Ton in Text."
    @Generable struct Arguments {
        @Guide(description: "search, at, summary oder audio") var action: String
        @Guide(description: "Bei search: Suchwörter, sonst leer") var query: String
        @Guide(description: "Bei at: Zeitpunkt ISO 8601 lokal, z. B. 2026-12-10T15:00; bei summary: Beginn; sonst leer") var time: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action), "query": .string(a.query)]
        if !a.time.isEmpty { input[a.action == "summary" ? "from" : "time"] = .string(a.time) }
        return await runTool(name, .object(input))
    }
}
#endif

#if os(macOS)
@available(iOS 26.0, macOS 26.0, *)
struct ReplacePointedTextAgentTool: Tool {
    let name = "replace_pointed_text"
    let description = "Ersetzt den vom Nutzer markierten Text durch den neuen. Nur wenn die Anfrage einen Block ⟦gezeigt⟧ mit der Aufforderung dazu enthält."
    @Generable struct Arguments {
        @Guide(description: "Der vollständige neue Text, ohne Anführungszeichen und Erklärung") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, .object(["text": .string(a.text)]))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct SendMessageAgentTool: Tool {
    let name = "send_message"
    let description = "Schickt eine WhatsApp- oder iMessage-Nachricht an eine Person aus den Kontakten. Du KANNST Nachrichten schicken – benutze dafür immer dieses Werkzeug. Der Nutzer gibt vorher im Freigabe-Fenster sein OK."
    @Generable struct Arguments {
        @Guide(description: "Name des Empfängers, z. B. Clemens") var to: String
        @Guide(description: "Die Nachricht, so wie der Nutzer sie schicken würde") var text: String
        @Guide(description: "whatsapp oder imessage") var app: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, .object(["to": .string(a.to), "text": .string(a.text), "app": .string(a.app.isEmpty ? "whatsapp" : a.app)]))
    }
}
#endif

@available(iOS 26.0, macOS 26.0, *)
struct PlacesTool: Tool {
    let name = "find_places"
    let description = "Sucht Orte in der Nähe (Restaurants, Geschäfte …), nach Entfernung sortiert."
    @Generable struct Arguments {
        @Guide(description: "Was gesucht wird, z. B. Pizzeria") var query: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, ["query": .string(a.query)]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct ShowPlacesTool: Tool {
    let name = "show_places"
    let description = "Zeigt passende Orte aus find_places zusätzlich auf der Karte an."
    @Generable struct Arguments {
        @Guide(description: "Nummern aus find_places, z. B. '1, 3', leer für alle") var numbers: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, ["numbers": .string(a.numbers)]) }
}

@available(iOS 26.0, macOS 26.0, *)
struct NavigateTool: Tool {
    let name = "navigate"
    let description = "Startet die Navigation (Google Maps oder Apple Karten) zu einer Nummer aus find_places, einem Ort oder einer Adresse."
    @Generable struct Arguments {
        @Guide(description: "Nummer aus find_places, Ortsname oder Adresse") var destination: String
        @Guide(description: "Fortbewegung", .anyOf(["driving", "walking", "transit", "bicycling"])) var mode: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["destination": .string(a.destination), "mode": .string(a.mode)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct OpenAppTool: Tool {
    let name = "open_app"
    let description = "Öffnet eine App (WhatsApp, YouTube, Google Maps, Telefon, Mail …), optional mit Text/Suche."
    @Generable struct Arguments {
        @Guide(description: "Name der App") var app: String
        @Guide(description: "Suchbegriff, Nachricht oder Nummer, sonst leer") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["app": .string(a.app)]
        if !a.text.isEmpty { input["text"] = .string(a.text) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct SwitchPersonaTool: Tool {
    let name = "switch_persona"
    let description = "Übergibt sofort an eine andere Persona, wenn der Nutzer mit ihr reden will. Als Erstes aufrufen, nichts dazu sagen."
    @Generable struct Arguments {
        @Guide(description: "Name der Persona") var name: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, .object(["name": .string(a.name)]))
    }
}

/// Nur suchen – mit den vielen Feldern von `browser` landete der Suchbegriff beim kleinen Modell oft im falschen.
@available(iOS 26.0, macOS 26.0, *)
struct WebSearchTool: Tool {
    let name = "web_search"
    let description = "Sucht Aktuelles im Internet (Nachrichten, Ergebnisse, Preise, Öffnungszeiten). Nicht für Allgemeinwissen oder Rechnen."
    @Generable struct Arguments {
        @Guide(description: "Vollständiger Suchbegriff, z. B. 'Bundesliga Ergebnisse gestern'") var query: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool("browser", ["action": "search", "query": .string(a.query)], as: name)
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct BrowserTool: Tool {
    let name = "browser"
    let description = "Eigener Webbrowser: im Internet suchen, Seiten öffnen, lesen, Elemente anklicken, Felder ausfüllen, Bilder und Logos speichern, Farben und Schriften auslesen."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["search", "open", "read", "click", "type", "back", "show", "images", "save", "style"])) var action: String
        @Guide(description: "Bei search: Suchbegriff; bei open, images, style: Adresse; sonst leer") var value: String
        @Guide(description: "Bei click/type: Element-Nummer aus der Seitenbeschreibung; bei save: Bildnummer aus images oder logo; sonst leer") var target: String
        @Guide(description: "Bei type: einzutragender Text, sonst leer") var text: String
        @Guide(description: "Bei type: danach abschicken") var submit: Bool
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action), "submit": .bool(a.submit)]
        if !a.value.isEmpty, ["open", "search", "images", "style"].contains(a.action) { input[a.action == "search" ? "query" : "url"] = .string(a.value) }
        if !a.target.isEmpty { input["target"] = .string(a.target) }
        if !a.text.isEmpty { input["text"] = .string(a.text) }
        return await runTool(name, .object(input))
    }
}

#if os(macOS)
@available(macOS 26.0, *)
struct CreateFileAgentTool: Tool {
    let name = "create_file"
    let description = "Erstellt eine Datei und öffnet sie: PDF, Word, Excel, PowerPoint, Text. Der Inhalt ist Markdown."
    @Generable struct Arguments {
        @Guide(description: "Dateiname mit Endung, z. B. Packliste.pdf") var name: String
        @Guide(description: "Vollständiger Inhalt als Markdown") var content: String
    }
    func call(arguments a: Arguments) async throws -> String { await runTool(name, ["name": .string(a.name), "content": .string(a.content)]) }
}

@available(macOS 26.0, *)
struct VideoAgentTool: Tool {
    let name = "video"
    let description = "Schneidet die letzten Fotos oder Videos aus der Fotomediathek oder eine Datei zu einem fertigen Film."
    @Generable struct Arguments {
        @Guide(description: "Wie viele der letzten Aufnahmen, 0 wenn eine Datei genannt ist") var count: Int
        @Guide(description: "Was aus der Mediathek", .anyOf(["photo", "video", "all"])) var kind: String
        @Guide(description: "Sekunden je Aufnahme, 0 wenn nicht genannt") var seconds: Double
        @Guide(description: "Pfad einer Video- oder Fotodatei oder eines Ordners, sonst leer") var file: String
        @Guide(description: "Bei einer Videodatei: ab Sekunde, sonst 0") var start: Double
        @Guide(description: "Bei einer Videodatei: bis Sekunde, 0 = bis zum Ende") var end: Double
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = [:]
        if a.seconds > 0 { input["seconds"] = .double(a.seconds) }
        if a.file.isEmpty {
            input["kind"] = .string(a.kind); input["count"] = .int(max(1, a.count))
        } else {
            var clip: [String: JSON] = ["source": .string(a.file)]
            if a.start > 0 || a.end > 0 { clip["start"] = .double(a.start) }
            if a.end > 0 { clip["end"] = .double(a.end) }
            input["clips"] = .array([.object(clip)])
        }
        return await runTool(name, .object(input))
    }
}

@available(macOS 26.0, *)
struct FilesAgentTool: Tool {
    let name = "mac_files"
    let description = "Dateien auf dem Mac: nach Namen suchen, Ordner auflisten, Inhalt lesen (auch PDF, Word, Bilder), öffnen."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["find", "list", "read", "open"])) var action: String
        @Guide(description: "Bei find: Namensteil, sonst leer") var query: String
        @Guide(description: "Bei find/list: downloads, dokumente, schreibtisch, sonst leer") var folder: String
        @Guide(description: "Bei read/open: vollständiger Pfad aus find, sonst leer") var path: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action)]
        for (k, v) in ["query": a.query, "folder": a.folder, "path": a.path] where !v.isEmpty { input[k] = .string(v) }
        return await runTool(name, .object(input))
    }
}
#endif

@available(iOS 26.0, macOS 26.0, *)
struct AlarmTool: Tool {
    let name = "manage_alarms"
    let description = "Wecker auflisten, stellen, ändern, ein-/ausschalten, löschen, SafeWake an/aus, Morning Briefing an/aus, Nachwecker stoppen."
    @Generable struct Arguments {
        @Guide(description: "Aktion", .anyOf(["list", "set", "change", "enable", "disable", "delete", "safewake_on", "safewake_off", "briefing_on", "briefing_off", "stop_followups"])) var action: String
        @Guide(description: "Uhrzeit HH:mm, leer wenn unbekannt") var time: String
        @Guide(description: "Nur wenn der Nutzer ausdrücklich eine Wiederholung nennt: täglich, werktags, wochenende oder Tage wie 'mo,fr'. Sonst leer.") var repeatRule: String
        @Guide(description: "Bei einmalig: heute, morgen oder yyyy-MM-dd, sonst leer") var date: String
        @Guide(description: "Nur bei change: neue Uhrzeit HH:mm, sonst leer") var newTime: String
        @Guide(description: "Bezeichnung/Beschreibung des Weckers (bei set oder change), '-' zum Entfernen, sonst leer") var label: String
        @Guide(description: "Bei set/change: 'ja' nur wenn danach Morning Briefing mit Musik laufen soll (z. B. 'weck mich'), 'nein' sonst, leer bei change ohne Briefing-Wunsch") var briefing: String
        @Guide(description: "'iphone' nur wenn der Nutzer ausdrücklich das iPhone oder Handy als Weckgerät nennt, sonst leer") var device: String
    }
    func call(arguments a: Arguments) async throws -> String {
        var input: [String: JSON] = ["action": .string(a.action)]
        if !a.time.isEmpty { input["time"] = .string(a.time) }
        if !a.repeatRule.isEmpty { input["repeat"] = .string(a.repeatRule) }
        if !a.date.isEmpty { input["date"] = .string(a.date) }
        if !a.newTime.isEmpty { input["new_time"] = .string(a.newTime) }
        if !a.label.isEmpty { input["label"] = .string(a.label) }
        if !a.briefing.isEmpty { input["briefing"] = .string(a.briefing) }
        if !a.device.isEmpty { input["device"] = .string(a.device) }
        return await runTool(name, .object(input))
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct ForgetTool: Tool {
    let name = "forget_fact"
    let description = "Löscht eine gemerkte Notiz über den Nutzer."
    @Generable struct Arguments {
        @Guide(description: "Worum es ging, z. B. 'Vegetarier'") var text: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["text": .string(a.text)])
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct MusicTool: Tool {
    let name = "play_music"
    let description = "Spielt einen Song, Künstler oder eine Playlist in Spotify. Mehrere Songs nacheinander in einem Aufruf."
    @Generable struct Arguments {
        @Guide(description: "Suchbegriff, z. B. Titel und Künstler. Mehrere Songs mit ; trennen. Bei einer Playlist: Playlist und dann ihr Name") var query: String
    }
    func call(arguments a: Arguments) async throws -> String {
        await runTool(name, ["query": .string(a.query)])
    }
}

#endif
