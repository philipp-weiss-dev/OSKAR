import Foundation

extension Prefs {
    /// Rückfragen im laufenden Gespräch per Stimme beantworten. Ablehnen und „anders …“ gehen immer,
    /// freigeben nur bei Nachrichten, deren Empfänger und voller Text zu sehen sind – alles andere braucht einen Klick.
    static var voiceApproval: Bool {
        get { UserDefaults.standard.object(forKey: "voiceApproval") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "voiceApproval") }
    }
}

/// Vorschau einer heiklen Aktion: was genau passieren würde.
/// Entsteht nur aus der Sicherheitsfrage (`Safety`) und den echten Werkzeug-Parametern – nie aus dem, was das
/// Modell darüber erzählt. Sonst könnte es etwas anderes behaupten, als es gleich tut.
struct ActionPreview: Identifiable, Equatable {
    enum Kind: Equatable { case message, delete, calendar, credentials, payment, script, other }
    struct Row: Equatable { let label: String; let value: String }

    let id = UUID()
    let kind: Kind
    let title: String
    var rows: [Row] = []
    /// Langer Text (Nachricht, Skript, Frage) – ungekürzt, in der Ansicht scrollbar.
    var body = ""
    var note: String?
    let allowLabel: String
    let denyLabel: String
    /// Darf ein gesprochenes „ja, schick ab“ diese Aktion freigeben?
    var voiceMayAllow = false
    /// „Anders …“ anbieten? Nur wo sich mit dem Wunsch etwas anfangen lässt – nicht beim Nachspielen eines festen Ablaufs
    /// und nicht bei Zugangsdaten (dort tippt man sonst leicht ein Passwort hinein, das dann ans Modell ginge).
    var offersChange = true

    /// Steht in `body` ein Skript, das sich erklären lässt? (Den Inhalt eines Kurzbefehls kann OSKAR nicht lesen.)
    var explainable = false

    /// Was sich hier dauerhaft erlauben lässt (leer = nur dieses eine Mal).
    var always: [AllowRules.Rule] = []

    /// Hinweis bei langen Texten, damit niemand das Ende übersieht.
    var lengthHint: String? {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).count
        guard body.count > 400 || lines > 8 else { return nil }
        return "\(body.count) Zeichen – bis zum Ende scrollen"
    }

    // MARK: Aufbau

    /// `question`: Frage aus `Safety` (kürzt lange Texte). `input`: echte Parameter, daraus kommt der volle Text.
    /// `recipientResolved`: OSKAR hat den Empfänger selbst nachgeschlagen (Kontakte bzw. Chat per Name geöffnet). Ohne das –
    /// das Modell verlangt den „gerade offenen Chat“ – sagt es die Vorschau dazu, und freigegeben wird nur per Klick.
    @MainActor
    static func make(question: String, tool: String? = nil, input: JSON = .null, recipientResolved: Bool = false) -> ActionPreview {
        var p = build(question: question, tool: tool, input: input, recipientResolved: recipientResolved)
        if let tool, p.kind == .script { p.always = AllowRules.candidates(tool, input) }
        return p
    }

    @MainActor
    private static func build(question: String, tool: String?, input: JSON, recipientResolved: Bool) -> ActionPreview {
        func text(_ key: String) -> String { visible(input[key]?.string ?? "") }
        // Erste Zeile der Frage: App und Taste stammen aus den Bedienungshilfen, nicht vom Modell
        let headline = visible(question.components(separatedBy: "\n").first ?? question)

        switch tool {
        case "send_message":
            let to = text("to").trimmingCharacters(in: .whitespacesAndNewlines)
            let app = Safety.messageChannel(input)
            let secret = hasSecret(text("text"))
            let notes = [secret ? "Die Nachricht enthält Zugangsdaten." : nil,
                         recipientResolved ? nil : "Das ist der gerade offene Chat – nicht in deinen Kontakten nachgeschlagen. Bitte prüf, ob er der richtige ist."]
                .compactMap { $0 }
            return .init(kind: secret ? .credentials : .message, title: "Das würde ich verschicken",
                         rows: [.init(label: "An", value: to.isEmpty ? "der gerade offene Chat" : to), .init(label: "Über", value: app)],
                         body: text("text"), note: notes.isEmpty ? nil : notes.joined(separator: " "),
                         allowLabel: "Senden", denyLabel: "Nicht senden",
                         // Nur, wenn OSKAR den Empfänger selbst nachgeschlagen hat und er samt Text wirklich dasteht
                         voiceMayAllow: recipientResolved && !secret && !to.isEmpty && !text("text").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case "phone_call":
            return .init(kind: .other, title: "Hier würde ich anrufen",
                         rows: [.init(label: "Bei", value: text("to")), .init(label: "Nummer", value: text("number")), .init(label: "Quelle", value: text("source"))],
                         body: text("preview"), note: text("note"), allowLabel: "Anrufen", denyLabel: "Nicht anrufen")
        case "whatsapp_react":
            return .init(kind: .message, title: "So würde ich reagieren",
                         rows: [.init(label: "Chat", value: text("chat")), .init(label: "Reaktion", value: text("emoji")),
                                .init(label: "Auf", value: text("match"))],
                         allowLabel: "Reagieren", denyLabel: "Nicht reagieren")
        case "manage_alarms", "edit_reminder", "forget_fact":
            return .init(kind: .delete, title: "Das würde ich löschen", body: visible(question),
                         note: "Lässt sich nicht rückgängig machen.", allowLabel: "Löschen", denyLabel: "Behalten")
        case "run_shortcut":
            return .init(kind: .script, title: "Diesen Kurzbefehl würde ich starten",
                         rows: [.init(label: "Name", value: text("name"))], body: text("input"),
                         note: "Was er tut, kann OSKAR nicht prüfen.", allowLabel: "Starten", denyLabel: "Nicht starten")
        case "mac_applescript":
            return .init(kind: .script, title: "Dieses Skript würde ich ausführen", body: text("script"),
                         note: "Es kann Daten oder Apps verändern.", allowLabel: "Ausführen", denyLabel: "Nicht ausführen", explainable: true)
        case "mac_shell":
            return .init(kind: .script, title: "Diesen Befehl würde ich ausführen", rows: text("folder").isEmpty ? [] : [.init(label: "Ordner", value: text("folder"))],
                         body: text("command"), note: "Er kann Dateien oder Einstellungen verändern.", allowLabel: "Ausführen", denyLabel: "Nicht ausführen", explainable: true)
        #if os(macOS)
        case "own_tool":
            return .init(kind: .script, title: "Dieses selbst gebaute Werkzeug würde ich benutzen", rows: [.init(label: "Name", value: text("name"))],
                         body: OwnTools.question(input) ?? "", note: "Es darf ins Internet und Dateien verändern.", allowLabel: "Ausführen", denyLabel: "Nicht ausführen", explainable: true)
        #endif
        case "mac_type" where !text("text").isEmpty,
             "mac_ui" where input["action"]?.string == "set_text" && !text("text").isEmpty:
            let secret = hasSecret(text("text"))
            return .init(kind: secret ? .credentials : .message, title: "Das würde ich eintippen und abschicken",
                         rows: [.init(label: "Wo", value: headline)], body: text("text"),
                         note: secret ? "Der Text enthält Zugangsdaten." : nil, allowLabel: "Abschicken", denyLabel: "Nicht abschicken")
        default:
            return fromQuestion(question)
        }
    }

    /// Fragen ohne Parameter (Klick, Menü, Taste, Browser, Zugangsdaten, vorgeführte Abläufe): die ganze Frage zeigen.
    /// Die Art bestimmt hier nur Zeichen und Beschriftung – per Stimme freigeben lässt sich davon nichts.
    @MainActor
    private static func fromQuestion(_ question: String) -> ActionPreview {
        let q = visible(question)
        func has(_ pattern: String) -> Bool { q.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        if hasSecret(q) || has(#"zugangsdaten|passwor|kennwort"#) {
            return .init(kind: .credentials, title: "Zugangsdaten eintragen", body: q, allowLabel: "Eintragen", denyLabel: "Nicht eintragen")
        }
        if q.range(of: Safety.moneyWords, options: .regularExpression) != nil {
            return .init(kind: .payment, title: "Hier könnte es um Geld gehen", body: q, allowLabel: "Erlauben", denyLabel: "Nicht erlauben")
        }
        if has(#"lösch|delete|papierkorb|trash|entfern|remove|leeren|empty|erase|formatier"#) {
            return .init(kind: .delete, title: "Das würde ich löschen", body: q, note: "Lässt sich vielleicht nicht rückgängig machen.",
                         allowLabel: "Löschen", denyLabel: "Nicht löschen")
        }
        if has(#"senden|sendet|abschick|schickt|weiterleit|posten|teilen|veröffentlich|\bsend\b|\breply\b|empfänger:"#) {
            return .init(kind: .message, title: "Das würde ich in deinem Namen abschicken", body: q,
                         allowLabel: "Abschicken", denyLabel: "Nicht abschicken")
        }
        if has(#"\btermin|kalender"#) {
            return .init(kind: .calendar, title: "Das würde ich im Kalender ändern", body: q, allowLabel: "Erlauben", denyLabel: "Nicht erlauben")
        }
        return .init(kind: .other, title: "Das würde ich tun", body: q, note: "Lässt sich vielleicht nicht rückgängig machen.",
                     allowLabel: "Erlauben", denyLabel: "Nicht erlauben")
    }

    private static func hasSecret(_ s: String) -> Bool { s.contains("⟨geheim") }

    /// Unsichtbare Zeichen, die Text in anderer Reihenfolge erscheinen lassen, sichtbar machen –
    /// sonst sähe die Vorschau anders aus als das, was wirklich verschickt wird.
    static func visible(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: out.append(contentsOf: "[Richtungszeichen]".unicodeScalars)
            case 0x200B, 0x2060, 0xFEFF, 0xE0000...0xE001F: out.append(contentsOf: "[unsichtbar]".unicodeScalars)
            case 0x0D, 0x2028, 0x2029, 0x0B, 0x0C: out.append("\n")
            default: out.append(u)
            }
        }
        return String(out)
    }
}

/// Gesprochene Antwort auf eine Rückfrage. Freigeben ist eine Sicherheitsentscheidung: Es zählt nur, was als
/// GANZER Satz einer kurzen, festen Form entspricht. Verneinung gewinnt immer, alles Unklare gibt nichts frei.
enum SpokenAnswer: Equatable {
    case allow
    case deny
    /// „anders …“: ablehnen und den Wunsch weiterreichen (leer = noch nicht gesagt, was anders sein soll).
    case change(String)
    case unclear

    private static let no: Set<String> = ["nein", "nee", "nö", "ne", "nicht", "nichts", "nie", "niemals", "kein", "keine", "keinen", "keinesfalls",
                                          "stopp", "stop", "abbrechen", "abbruch", "vergiss", "lass", "lieber",
                                          "no", "not", "nope", "never", "don't", "dont", "cancel"]
    /// Zögern: weder ja noch nein – die Frage bleibt offen.
    private static let hold: Set<String> = ["warte", "wart", "halt", "moment", "aber", "wait", "hold", "but", "vielleicht", "maybe"]
    /// Womit ein Änderungswunsch beginnt.
    private static let changeStart = #"(anders|ändere?|änder\w*|stattdessen|lieber|sondern|schreib\w*|sag\w*|change|instead|rather)"#
    private static let lead = #"(ja|jaja|nein|nee|nö|ne|yes|no|warte|moment|halt|stopp|stop|aber|but|oskar|mach|machs|mach's|mach es|das|bitte)"#

    static func classify(_ heard: String) -> SpokenAnswer {
        let raw = heard.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        let low = raw.lowercased()
        let words = low.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        guard !words.isEmpty else { return .unclear }
        let negated = words.contains(where: no.contains)

        // Änderungswunsch: lehnt immer ab, darf darum großzügiger erkannt werden
        if let wish = changeWish(raw) { return .change(wish) }

        // Verneinung schlägt jede Zustimmung. In langen Sätzen (Gespräch im Raum) bleibt die Frage nur offen.
        if negated { return words.count <= 6 || no.contains(words[0]) ? .deny : .unclear }
        if words.contains(where: hold.contains) { return .unclear }
        // Rückfragender Ton („Ja?“) ist keine Zustimmung
        if raw.contains("?") { return .unclear }

        var rest = words
        if rest.first == "oskar" { rest.removeFirst() }
        if rest.last == "oskar" { rest.removeLast() }
        guard (1...6).contains(rest.count) else { return .unclear }
        let s = rest.joined(separator: " ")
        let de = #"(ja|jawohl)( bitte)?"#
        let deVerb = #"(schick|schicke|sende|send)( (es|das|sie|die nachricht))? (jetzt )?(ab|los)|schick's ab|schicks ab|(abschicken|absenden|senden)|(sende|send) (es|das|sie|die nachricht)"#
        let en = #"yes( please)?"#
        let enVerb = #"send it|send (that|the message)|go ahead and send it"#
        let forms = "^(\(de)|\(en)|((ja|jawohl) )?(bitte )?(\(deVerb))( bitte)?|(yes )?(please )?(\(enVerb))( please)?)$"
        return s.range(of: forms, options: .regularExpression) != nil ? .allow : .unclear
    }

    /// Wortlaut nach „anders“, „nein, schreib lieber …“, „ja, aber sag …“ – oder nil, wenn es kein Änderungswunsch ist.
    private static func changeWish(_ raw: String) -> String? {
        let sep = #"[\s,.:;!–-]+"#
        guard let start = raw.range(of: "(?i)^(\(lead)\(sep))*\(changeStart)(?![\\p{L}'])", options: .regularExpression) else { return nil }
        let head = raw[start].lowercased()
        let rest = raw[start.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;!?–-\n\t"))
        // „anders: …“ → nur der Wunsch; „schreib …“, „lieber …“ gehören zum Wunsch dazu
        if head.hasSuffix("anders") { return rest }
        // „schreib nicht“, „lieber nicht“, „sag nein“: schlicht nein
        let restWords = rest.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        if let first = restWords.first, restWords.count <= 2, no.contains(first), first != "lieber" { return nil }
        guard !rest.isEmpty else { return head.range(of: #"(änder\w*|change)$"#, options: .regularExpression) != nil ? "" : nil }
        let verb = raw.range(of: "(?i)\(changeStart)(?![\\p{L}'])", options: .regularExpression, range: start)?.lowerBound ?? start.lowerBound
        return String(raw[verb...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
