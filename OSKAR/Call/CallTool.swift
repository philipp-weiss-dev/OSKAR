#if os(macOS)
import Foundation

/// Werkzeug `phone_call`: klärt Nummer und Voraussetzungen vor der Freigabe, startet danach das Gespräch.
@MainActor
enum CallTool {
    typealias Problem = CallError

    /// Ergänzt die Eingabe um geprüfte Nummer, Herkunft und den Text der Vorschau.
    static func resolve(_ input: JSON) async -> Result<JSON, Problem> {
        guard case .object(var d) = input else { return .failure(Problem("Angaben fehlen.")) }
        guard !CallSession.shared.isActive else { return .failure(Problem("Es läuft schon ein Anruf bei \(CallSession.shared.who).")) }
        func text(_ k: String) -> String { (input[k]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let to = text("to"), request = cleanRequest(text("request"))
        guard !to.isEmpty else { return .failure(Problem("Nicht angerufen: Es ist unklar, wen. Frag den Nutzer.")) }
        guard !request.isEmpty else { return .failure(Problem("Nicht angerufen: Es ist unklar, worum es geht. Frag den Nutzer.")) }

        let found: (name: String, number: String, source: String)
        switch await number(for: to, given: text("number")) {
        case .failure(let p): return .failure(p)
        case .success(let hit): found = hit
        }
        if let why = forbidden(found.number) { return .failure(Problem(why)) }

        guard await CallDevices.loopback() != nil else { return .failure(Problem(CallSession.noCable)) }
        guard await CallMouth.canHear() else { return .failure(Problem("Noch nicht angerufen: OSKAR darf den Ton des Macs nicht mithören. " + CallEar.permissionHint)) }

        d["to"] = .string(found.name); d["number"] = .string(found.number); d["source"] = .string(found.source); d["request"] = .string(request)
        let p = plan(.object(d))
        var lines = ["„\(p.opening)“"]
        if !p.wishes.isEmpty { lines.append("Wünsche: \(p.wishes)") }
        lines.append("Auf Nachfrage sage ich: dein Name" + (p.details.isEmpty ? "" : ", \(p.details)") + ". Alles andere frage ich dich.")
        lines.append("Dauer im Kalender: \(p.minutes) Minuten")
        d["preview"] = .string(lines.joined(separator: "\n\n"))
        guard let mind = CallBrain(plan: p).minds.first else {
            return .failure(Problem("Nicht angerufen: Für Telefonate brauche ich die KIT KI-Toolbox oder Claude (Schlüssel in den Einstellungen unter „Gehirn“). Das Modell auf dem Gerät ist dafür nicht sicher genug."))
        }
        d["note"] = .string("Passt ein Termin in deinen Kalender, sage ich ihn zu und trage ihn ein. "
            + "Was gesagt wird, geht als Text an \(mind.backend.rawValue), dazu deine freien Zeiten ohne Titel.")
        return .success(.object(d))
    }

    /// Nur nach der Freigabe aufrufen.
    static func start(_ input: JSON) -> ToolOutput {
        guard !CallSession.shared.isActive else { return .error("Es läuft schon ein Anruf.") }
        CallSession.shared.begin(plan(input))
        return .text("Freigegeben, der Anruf bei \(input["to"]?.string ?? "") startet gleich; das Gespräch läuft ab jetzt von allein. Es ist noch NICHTS vereinbart. "
            + "Sag nur in einem kurzen Satz, dass du jetzt anrufst und dich danach meldest, und dass in der Telefon-App vielleicht noch „Anrufen“ zu klicken ist.")
    }

    static func plan(_ i: JSON) -> CallPlan {
        func text(_ k: String) -> String { (i[k]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let full = NSFullUserName(), short = Prefs.userName
        return CallPlan(who: text("to"), number: text("number"), request: text("request"), wishes: text("wishes"), details: text("details"),
                        minutes: min(480, max(10, i["minutes"]?.int ?? 60)), title: text("title").isEmpty ? text("to") : text("title"),
                        caller: short.isEmpty || full.localizedCaseInsensitiveContains(short) ? full : short)
    }

    /// „Ich möchte gern einen Termin vereinbaren.“ → „einen Termin vereinbaren“
    static func cleanRequest(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?i)^(ich )?(möchte|würde|will)( gerne?)?\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!…„“\""))
    }

    // MARK: Nummer

    private static func number(for to: String, given: String) async -> Result<(name: String, number: String, source: String), Problem> {
        if digits(given).count >= 3 {
            let said = digits(ToolBox.currentRequest + " " + ToolBox.previousRequest)
            return .success((to, dialable(given), said.contains(digits(given)) ? "von dir genannt" : "vom Modell genannt, bitte prüfen"))
        }
        if digits(to).count >= 5, to.allSatisfy({ !$0.isLetter }) { return .success((to, dialable(to), "von dir genannt")) }
        let people = ((try? await MacMessages.contacts(matching: to)) ?? []).filter { !$0.phones.isEmpty }
        if people.count > 1, !people.contains(where: { $0.name.caseInsensitiveCompare(to) == .orderedSame }) {
            return .failure(Problem("Nicht angerufen: „\(to)“ passt auf mehrere Kontakte (\(people.prefix(5).map(\.name).joined(separator: ", "))). Frag, wer gemeint ist."))
        }
        if let p = people.first(where: { $0.name.caseInsensitiveCompare(to) == .orderedSame }) ?? people.first, let n = p.phones.first {
            return .success((p.name, dialable(n), "aus deinen Kontakten"))
        }
        if let p = await AppLauncher.phone(of: to) { return .success((p.name, dialable(p.phone), "Apple Karten" + (p.address.isEmpty ? "" : ", \(p.address)"))) }
        return .failure(Problem("Nicht angerufen: Keine Nummer für „\(to)“ in Kontakten oder Karten. Such sie mit browser oder frag den Nutzer danach."))
    }

    static func digits(_ s: String) -> String { s.filter(\.isNumber) }

    /// Kurznummern (116117) bleiben, alles andere mit Landesvorwahl.
    static func dialable(_ s: String) -> String { digits(s).count <= 6 ? digits(s) : "+" + MacMessages.normalize(s) }

    /// Notruf und teure Sondernummern wählt OSKAR nie.
    static func forbidden(_ number: String) -> String? {
        let n = digits(number)
        if ["110", "112", "911", "999", "144", "117", "118", "19222"].contains(n) { return "Notrufnummern rufe ich nie selbst an. Im Notfall bitte sofort selbst 112 wählen." }
        if n.range(of: #"^(49)?0?(900|137|138|180)\d|^118\d{2,3}$|^4911 ?8\d"#, options: .regularExpression) != nil { return "Das ist eine kostenpflichtige Sondernummer, die rufe ich nicht an." }
        return nil
    }
}
#endif
