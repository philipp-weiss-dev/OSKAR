import Foundation

/// Welches Gehirn OSKAR benutzt.
enum AIEngine: String, CaseIterable, Identifiable {
    /// Lokal zuerst (offline, kostenlos), Claude als Rückfallebene – und umgekehrt, falls lokal nicht geht.
    case auto
    /// Nur das Modell auf dem Gerät (Apple Intelligence oder das geladene, siehe `LocalBrainChoice`).
    case local
    /// Nur Claude in der Cloud.
    case claude
    /// Nur die KI-Toolbox des KIT (OpenAI-kompatibel).
    case kit

    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatisch"
        case .local: return "Nur lokal (auf dem Gerät)"
        case .claude: return "Nur Claude"
        case .kit: return "Nur KIT KI-Toolbox"
        }
    }
}

enum Backend: String { case local = "lokal", kit = "KIT KI-Toolbox", claude = "Claude" }

/// Leitet Anfragen an das lokale Modell oder Claude – mit gegenseitigem Fallback,
/// damit OSKAR antwortet, solange mindestens eins von beiden verfügbar ist.
@MainActor
final class Assistant {
    private let claude = OskarAgent()
    private let kit = KitToolboxAgent()
    private var local: AnyObject?
    private(set) var lastBackend: Backend?
    var onStatus: ((String) -> Void)? {
        didSet {
            claude.onStatus = onStatus
            kit.onStatus = onStatus
            if #available(iOS 26.0, macOS 26.0, *) { LocalAgent.onStatus = onStatus }
        }
    }

    /// Bildschirmsteuerung auf dem Mac braucht Bildverständnis → das kann nur Claude.
    private static var needsVision: Bool {
        #if os(macOS)
        return Prefs.computerControl
        #else
        return false
        #endif
    }

    /// Reihenfolge der Backends für die aktuelle Situation.
    static func plan() throws -> [Backend] {
        let localStatus = LocalModel.status
        let hasKey = !Keychain.get("anthropicKey").isEmpty
        let preferClaude = needsVision
        let personaNeedsStrong = hasKey && !Personas.active.isDefault && Personas.active.prompt.count > 300

        let order: [Backend]
        switch Personas.activeEngine {
        case .local: order = [.local]
        case .claude: order = [.claude]
        case .kit: order = [.kit]
        // Lokal (offline, kostenlos) → KIT (kostenlos im KIT-Netz) → Claude (stärkstes Modell)
        // Persona mit eigenem Charaktertext: das kleine lokale Modell verliert darüber leicht die Werkzeuge → Claude zuerst
        case .auto: order = preferClaude || personaNeedsStrong ? [.claude, .local, .kit] : [.local, .kit, .claude]
        }
        let usable = order.filter {
            switch $0 {
            case .local: return localStatus.available
            case .kit: return KitToolboxAgent.isConfigured
            case .claude: return hasKey
            }
        }
        guard !usable.isEmpty else {
            var why: [String] = []
            if order.contains(.local) { why.append(localStatus.reason) }
            if order.contains(.kit) { why.append("KI-Toolbox nicht eingerichtet (API-Key und Modell).") }
            if order.contains(.claude) { why.append("Kein Claude-API-Key hinterlegt.") }
            throw NSError(domain: "OSKAR", code: 30, userInfo: [NSLocalizedDescriptionKey: why.joined(separator: " ")])
        }
        return usable
    }

    /// Muss für die Anfrage eine Mac-App bedient werden (das kann das lokale Modell nicht)?
    static func needsAppControl(_ text: String) -> Bool {
        #if os(macOS)
        guard Prefs.computerControl else { return false }
        let t = PointText.stripped(text).lowercased() // gezeigter Inhalt darf das Modell nicht mitbestimmen
        // Erinnerungen, Termine, Wecker, Notizen erledigt das lokale Modell mit eigenen Werkzeugen
        if t.range(of: #"\b(erinner\w*|termin\w*|wecker|weck mich|kalender|merk dir|notier\w*|timer)\b"#, options: .regularExpression) != nil { return false }
        let apps = #"\b(whatsapp|telegram|signal|slack|teams|discord|threema|finder|termius|safari|chrome|firefox|mail|outlook|excel|word|powerpoint|keynote|pages|numbers|notion|obsidian|xcode|terminal|vs ?code|zoom|webex|systemeinstellungen|einstellungen von)\b"#
        let verbs = #"\b(reagier\w*|klick\w*|markier\w*|anpinn\w*|fixier\w*|weiterleit\w*|leite\w* .*weiter|archivier\w*|verbind\w*|trenn\w*|tipp\w* .*\bein\b|scroll\w*|bediene\w*)\b"#
        return t.range(of: apps, options: .regularExpression) != nil && t.range(of: #"\b(schick|schreib|send)\w*"#, options: .regularExpression) == nil
            || t.range(of: verbs, options: .regularExpression) != nil
        #else
        return false
        #endif
    }

    /// Hinweis für die nächste Anfrage (z. B. „deine letzte Antwort wurde unterbrochen“) – für Backends, deren Verlauf
    /// sich nicht nachträglich ändern lässt.
    private var pendingNote: String?
    /// Hinweis nach einem Persona-Wechsel – gilt nur für die nächste Anfrage kurz danach.
    private var switchNote: (text: String, at: Date)?

    /// Eine andere Persona hat übernommen: Sie soll wissen, dass sie gerade gerufen wurde.
    func personaSwitched(from old: String, to new: String) {
        switchNote = ("[Hinweis: Der Nutzer hat eben von \(old) zu dir (\(new)) gewechselt; der Verlauf davor stammt von \(old). "
            + "Kommentiere den Wechsel nicht und stell dich nicht vor. Hat er außer dem Wechsel nichts gefragt, antworte nur ganz knapp (z. B. „Ja?“ oder „Was gibt's?“); sonst beantworte direkt sein Anliegen.]", Date())
    }

    /// Der Nutzer hat OSKAR unterbrochen: Im Verlauf soll nur stehen, was wirklich gesagt wurde.
    /// War die Antwort schon fertig, wird sie im Claude-Verlauf gekürzt; sonst (abgebrochen, lokales Modell) bekommt die
    /// nächste Anfrage einen Hinweis.
    func noteInterrupted(question: String, spoken: String) {
        let said = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)
        let resume = " War sein Einwurf nur eine Zwischenfrage, beantworte sie kurz und biete an, dort weiterzumachen."
        if lastBackend == .claude, claude.noteInterrupted(spoken: said, answering: String(q)) {
            pendingNote = "[Hinweis: Du wurdest eben unterbrochen.\(resume)]"
            return
        }
        pendingNote = said.isEmpty
            ? "[Hinweis: Auf „\(q)“ wolltest du gerade antworten, aber der Nutzer hat dich unterbrochen, bevor etwas zu hören war.]"
            : "[Hinweis: Auf „\(q)“ hast du geantwortet: „\(said.suffix(220))“ – dann hat der Nutzer dich unterbrochen, den Rest hat er nicht gehört.\(resume)]"
    }

    /// `voice`: Antwort wird vorgelesen. `onSpeech`: gestreamter Text zum Vorlesen, während er entsteht.
    func ask(_ text: String, voice: Bool = false, onSpeech: ((String) -> Void)? = nil) async throws -> String {
        var text = pendingNote.map { "\($0)\n\(text)" } ?? text
        pendingNote = nil
        if let n = switchNote, Date().timeIntervalSince(n.at) < 120 { text = "\(n.text)\n\(text)" }
        switchNote = nil
        var lastError: Error?
        var backends = try Self.plan()
        // Lokal gewählt, aber eine App muss bedient werden → stärkeres Modell mit App-Werkzeugen vorziehen (falls eingerichtet)
        if backends.first == .local, Self.needsAppControl(text) {
            let stronger: [Backend] = [KitToolboxAgent.isConfigured ? .kit : nil, !Keychain.get("anthropicKey").isEmpty ? .claude : nil].compactMap { $0 }
            if !stronger.isEmpty {
                onStatus?("Das lokale Modell kann keine Apps bedienen – nutze \(stronger[0].rawValue) …")
                backends = stronger + backends
            }
        }
        // Werke bauen und ändern kann das kleine lokale Modell nicht
        if backends.first == .local, CreationCommand.needsStrongModel(ToolBox.currentRequest, open: CreationStage.shared.phase == .shown) || BoardCommand.needsStrongModel(ToolBox.currentRequest) {
            let stronger = backends.filter { $0 != .local }
            if !stronger.isEmpty { backends = stronger + [.local] }
        }
        for backend in backends {
            do {
                let answer: String
                switch backend {
                case .claude:
                    claude.voiceTurn = voice
                    claude.onSpeech = onSpeech
                    // Plaudern und kurze Fragen im Gespräch → schnelles Modell; Mac-Steuerung und Längeres → großes
                    // Hat die Persona ein eigenes Modell gewählt, bleibt es dabei (kein Wechsel aufs schnelle Modell)
                    let ownModel = !Personas.active.isDefault && Personas.active.model.hasPrefix("claude")
                    claude.fast = voice && Prefs.fastVoice && !ownModel && !Self.needsAppControl(text) && text.count < 300
                    claude.macTask = Self.needsAppControl(text)
                    defer { claude.onSpeech = nil; claude.voiceTurn = false; claude.fast = false; claude.macTask = false }
                    do {
                        answer = try await claude.ask(text)
                    } catch let e as ClaudeClient.ClientError where claude.fast {
                        // Schnelles Modell nicht verfügbar → einmal mit dem großen
                        onStatus?("Schnelles Modell nicht erreichbar (\(e.localizedDescription)) – nutze \(Personas.active.claudeModel) …")
                        claude.fast = false
                        answer = try await claude.ask(text)
                    }
                case .kit:
                    kit.onSpeech = onSpeech
                    defer { kit.onSpeech = nil }
                    answer = try await kit.ask(text)
                case .local:
                    guard #available(iOS 26.0, macOS 26.0, *) else { continue }
                    answer = try await localAgent().ask(text, voice: voice, onSpeech: onSpeech)
                }
                lastBackend = backend
                return answer
            } catch {
                // Vom Nutzer abgebrochen → nicht auf ein anderes Modell ausweichen.
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                lastError = error
                onStatus?(error is LocalAgentError ? "Das lokale Modell kommt nicht weiter – versuche Alternative …"
                                                   : "\(backend.rawValue) nicht erreichbar – versuche Alternative …")
            }
        }
        // Kein anderes Modell konnte übernehmen: ehrlich sagen, dass nichts passiert ist, statt eine Fehlermeldung zu zeigen
        if let e = lastError as? LocalAgentError, let said = e.errorDescription {
            lastBackend = .local
            return said
        }
        throw lastError ?? NSError(domain: "OSKAR", code: 31, userInfo: [NSLocalizedDescriptionKey: "Kein Modell verfügbar."])
    }

    #if os(macOS)
    /// Gezeigten Bildschirminhalt (PointContext) aus den Verläufen nehmen – er gilt nur für die eine Frage.
    func forgetPointed() {
        claude.forgetPointed()
        kit.forgetPointed()
    }
    #endif

    /// Gesprächskontext von einem anderen Gerät – als abgeschlossene Runde in jeden Verlauf, nie in eine Anfrage.
    func adopt(context: String) {
        claude.adopt(context: context)
        kit.adopt(context: context)
        if #available(iOS 26.0, macOS 26.0, *), LocalModel.status.available { localAgent().adopt(context: context) }
    }

    func prewarm() {
        #if os(macOS)
        // Das geladene Modell belegt rund 3 GB – nicht laden, wenn ohnehin KIT oder Claude antwortet
        if LocalModelStore.activeFolder != nil, ![.auto, .local].contains(Personas.activeEngine) { return }
        #endif
        if #available(iOS 26.0, macOS 26.0, *), LocalModel.status.available { localAgent().prewarm() }
    }

    func reset() {
        claude.reset()
        kit.reset()
        if #available(iOS 26.0, macOS 26.0, *) { (local as? LocalAgent)?.reset() }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private func localAgent() -> LocalAgent {
        if let a = local as? LocalAgent { return a }
        let a = LocalAgent()
        local = a
        return a
    }
}
