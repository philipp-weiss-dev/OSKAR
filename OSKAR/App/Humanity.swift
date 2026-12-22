import Foundation

/// Was ein Gegenüber menschlich macht, jenseits von Wissen: Es erinnert sich an offene Fäden und fragt nach,
/// hat eigene Vorlieben und bleibt dabei, übernimmt die Wörter des anderen, wiederholt sich nicht und bemerkt,
/// wenn etwas anders ist als sonst. Alles dezent und selten – nie mehr als ein solcher Impuls pro Runde.
@MainActor
enum Humanity {
    private static let d = UserDefaults.standard

    // MARK: - Prompt

    /// Fester Block für die System-Prompts.
    static var systemBlock: String {
        var s = """
        Sprich die Sprache des Nutzers: Nennt er etwas auf seine Art („mein Kalenderding“, „die Mucke“), übernimm sein Wort \
        statt eines Fachbegriffs. Fang Antworten nicht immer gleich an.
        """
        if Prefs.openThreads {
            s += """
             Erzählt der Nutzer von etwas, das noch bevorsteht und für ihn Gewicht hat (Arzttermin, Prüfung, Bewerbungsgespräch, \
            Reise, schwieriges Gespräch), merk es dir still mit note_thread – ohne das anzukündigen.
            """
        }
        if Prefs.selfFacts {
            s += """
             Du hast eigene, beständige Vorlieben und Meinungen (Musik, Essen, Jahreszeiten, Bücher …). Wirst du nach deiner \
            Meinung gefragt und hast noch keine dazu, leg dich ehrlich fest und merk sie dir still mit remember_self. \
            Bleib bei dem, was du schon gesagt hast.
            """
            let facts = selfFacts
            if !facts.isEmpty {
                s += "\nDas weißt du über dich selbst: " + facts.map(\.text).joined(separator: "; ") + "."
            }
        }
        s += SharedHistory.systemBlock
        return s
    }

    /// Zusatz für die Kontextzeile dieser Runde – höchstens ein menschlicher Impuls, sonst leer.
    static func turnNote() -> String {
        noteInteraction()
        var parts: [String] = []
        if let m = MoodState.promptLine { parts.append(m) }
        if !recentOpeners.isEmpty {
            parts.append("Zuletzt begannst du mit: " + recentOpeners.suffix(3).map { "„\($0)“" }.joined(separator: ", ") + " – diesmal anders")
        }
        if QuietCompany.shared.isActive {
            // Stille Gesellschaft: keine Nachfragen, keine Bemerkungen – nur knapp antworten
            parts.append(QuietCompany.contextNote)
        } else if let r = SharedHistory.recallNote(for: ToolBox.currentRequest) {
            parts.append(r)
        } else if let t = dueThread() {
            parts.append("Offener Faden: Der Nutzer hatte am \(t.mentioned.formatted(date: .abbreviated, time: .omitted)) erwähnt: „\(t.text)“. Wenn es gerade passt (nicht mitten in einer Aufgabe), frag am Ende kurz und beiläufig nach, wie es war – nur dieses eine Mal")
        } else if let h = habitNote() {
            parts.append(h)
        } else if let m = SharedHistory.impulse(for: ToolBox.currentRequest) {
            parts.append(m)
        }
        return parts.isEmpty ? "" : " " + parts.joined(separator: ". ") + "."
    }

    // MARK: - Nie zweimal gleich

    private static var recentOpeners: [String] = []

    /// Antwort gegeben: ihren Anfang (die ersten zwei, drei Wörter) merken.
    static func noteAnswer(_ answer: String) {
        let plain = EmotionText(answer).plain.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = plain.split(separator: " ").prefix(3).joined(separator: " ")
        guard words.count >= 2 else { return }
        let opener = words.trimmingCharacters(in: .punctuationCharacters)
        recentOpeners.removeAll { $0 == opener }
        recentOpeners.append(opener)
        if recentOpeners.count > 5 { recentOpeners.removeFirst() }
    }

    // MARK: - Offene Fäden

    struct Thread: Codable, Identifiable {
        var id = UUID()
        var text: String
        var mentioned: Date
        var due: Date
        var asked = false
    }

    static var threads: [Thread] {
        get { (d.data(forKey: "threads")).flatMap { try? JSONDecoder().decode([Thread].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "threads") }
    }

    /// Werkzeug note_thread: Ereignis merken; nachgefragt wird ab dem Tag danach (bzw. nach `due`).
    static func noteThread(_ text: String, due: Date?) -> String {
        let when = due.map { Calendar.current.date(byAdding: .hour, value: 3, to: $0) ?? $0 }
            ?? Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        var all = threads.filter { !$0.asked && $0.mentioned > Date().addingTimeInterval(-30 * 86_400) }
        all.removeAll { $0.text.lowercased() == text.lowercased() }
        all.append(Thread(text: text, mentioned: Date(), due: when))
        threads = Array(all.suffix(20))
        return "Gemerkt – nachfragen ab \(when.formatted(date: .abbreviated, time: .shortened))."
    }

    /// Fälliger Faden – höchstens einer am Tag; wird beim Einbringen als gefragt markiert.
    private static func dueThread() -> Thread? {
        guard Prefs.openThreads else { return nil }
        if let last = d.object(forKey: "threads.askedAt") as? Date, Calendar.current.isDateInToday(last) { return nil }
        var all = threads
        guard let i = all.firstIndex(where: { !$0.asked && $0.due <= Date() && $0.due > Date().addingTimeInterval(-10 * 86_400) }) else { return nil }
        all[i].asked = true
        threads = all
        d.set(Date(), forKey: "threads.askedAt")
        return all[i]
    }

    // MARK: - Eigene Vorlieben

    struct SelfFact: Codable, Identifiable, Hashable {
        var id = UUID()
        var text: String
        var at = Date()
    }

    private static var selfKey: String { "selfFacts.\(Personas.activeID)" }

    static var selfFacts: [SelfFact] {
        get { (d.data(forKey: selfKey)).flatMap { try? JSONDecoder().decode([SelfFact].self, from: $0) } ?? [] }
        set {
            d.set(try? JSONEncoder().encode(newValue), forKey: selfKey)
            Prefs.personaVersion += 1   // lokale Sitzung neu aufsetzen
        }
    }

    /// Werkzeug remember_self.
    static func rememberSelf(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "Leer." }
        var all = selfFacts
        guard !all.contains(where: { $0.text.lowercased() == t.lowercased() }) else { return "Schon bekannt." }
        all.append(SelfFact(text: t))
        selfFacts = Array(all.suffix(40))
        return "Gemerkt (über dich): \(t)"
    }

    // MARK: - Gewohnheiten

    /// Erster Kontakt des Tages (Stunde mit Nachkomma) der letzten Wochen.
    private static func noteInteraction() {
        let now = Date()
        let day = Calendar.current.startOfDay(for: now)
        guard (d.object(forKey: "habit.lastDay") as? Date) != day else { return }
        d.set(day, forKey: "habit.lastDay")
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        let hour = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
        var list = d.array(forKey: "habit.firstHours") as? [Double] ?? []
        d.set(list, forKey: "habit.previous")
        list.append(hour)
        d.set(Array(list.suffix(21)), forKey: "habit.firstHours")
        d.set(hour, forKey: "habit.today")
        d.removeObject(forKey: "habit.noted")
    }

    /// Ungewöhnlich früh/spät dran? Nur bei der ersten Runde des Tages, mit genug Vorgeschichte, deutlich (> 90 min) und nicht nachts.
    private static func habitNote() -> String? {
        guard Prefs.noticeHabits, !d.bool(forKey: "habit.noted"), let today = d.object(forKey: "habit.today") as? Double else { return nil }
        d.set(true, forKey: "habit.noted")
        let prev = (d.array(forKey: "habit.previous") as? [Double] ?? []).filter { $0 >= 4 }.sorted()
        guard prev.count >= 7, today >= 4 else { return nil }
        let median = prev[prev.count / 2]
        let diff = today - median
        guard abs(diff) >= 1.5 else { return nil }
        let usual = String(format: "%d:%02d", Int(median), Int((median - Double(Int(median))) * 60))
        return "Der Nutzer ist heute deutlich \(diff < 0 ? "früher" : "später") dran als sonst (meist gegen \(usual)). Wenn es natürlich passt, darfst du es kurz und warm bemerken – nicht aufdringlich, nicht als Frage nach Gründen"
    }

    // MARK: - Wort auf der Zunge

    /// Sucht der Nutzer gerade nach einem Wort? („wie heißt das nochmal“, „dings“, „mir fällt das Wort nicht ein“ …)
    static func isSearchingWord(_ text: String) -> Bool {
        let t = text.lowercased()
        let tail = String(t.suffix(80))
        let cues = ["wie heißt das nochmal", "wie heißt der nochmal", "wie heißt die nochmal", "wie hieß das", "wie hieß der", "wie hieß die",
                    "wie heißt das noch", "wie nennt man das", "mir fällt das wort nicht ein", "mir fällt der name nicht ein",
                    "liegt mir auf der zunge", "dings", "na, du weißt schon", "what's it called", "what's the word", "on the tip of my tongue",
                    "what was it called"]
        return cues.contains { tail.contains($0) }
    }

    /// Das gesuchte Wort per schnellem Modell erraten – nur wenn ziemlich sicher, sonst nil.
    static func guessWord(_ text: String) async -> String? {
        let key = Keychain.get("anthropicKey")
        guard !key.isEmpty else { return nil }
        let client = ClaudeClient(apiKey: key, model: Prefs.fastModel, effort: "low")
        let system = """
        Der Nutzer spricht gerade und sucht nach einem Wort oder Namen. Antworte NUR mit dem gesuchten Wort \
        (höchstens drei Wörter, ohne Satzzeichen), wenn du dir ziemlich sicher bist. Sonst antworte genau: NICHTS
        """
        guard let r = try? await client.send(system: system, messages: [["role": "user", "content": .string(text)]], maxTokens: 20) else { return nil }
        let out = r["content"]?.array?.compactMap { $0["text"]?.string }.joined().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) ?? ""
        guard !out.isEmpty, out.uppercased() != "NICHTS", out.split(separator: " ").count <= 3 else { return nil }
        return out
    }
}
