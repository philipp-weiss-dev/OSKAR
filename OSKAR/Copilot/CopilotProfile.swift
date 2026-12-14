import Foundation

/// Aufgabenprofil fürs Mitschauen: wann ein Schlüsselmoment ist, wie oft höchstens/mindestens geschaut wird,
/// wie OSKAR spricht und worauf es achtet.
struct CopilotProfile: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    /// So lange Ruhe nach Aktivität, bis ein Schritt als „vermutlich fertig“ gilt (Sekunden).
    let settle: TimeInterval
    /// Frühestens so lange nach dem letzten Blick wieder schauen (außer auf Zuruf / Sicherheit).
    let minInterval: TimeInterval
    /// Spätestens nach so langer Zeit wieder schauen (Sicherheitsnetz, falls das Auge nichts merkt).
    let maxInterval: TimeInterval
    /// Stillstand mit Person im Bild so lange → „festgefahren?“ (0 = nicht beachten).
    let stuck: TimeInterval
    /// Mindestabstand zwischen zwei normalen Kommentaren.
    let cooldown: TimeInterval
    /// Fehler erst ansprechen, wenn sie nach so vielen Sekunden noch da sind (Selbstkorrektur abwarten).
    let selfCorrection: TimeInterval
    /// Fehler mit dem starken Modell nachprüfen, bevor OSKAR etwas sagt.
    let verifyErrors: Bool
    /// Bild schärfer schicken (Handschrift, Code).
    let crisp: Bool
    /// Anleitung fürs Modell.
    let guidance: String
    /// Was OSKAR zu Beginn sagt.
    let greeting: String

    static let homework = CopilotProfile(
        id: "homework", title: "Hausaufgaben", symbol: "pencil.and.ruler",
        settle: 4, minInterval: 8, maxInterval: 60, stuck: 90, cooldown: 30, selfCorrection: 20,
        verifyErrors: true, crisp: true,
        guidance: """
        Du begleitest jemanden bei Hausaufgaben oder beim Lernen (auf Papier, im Heft oder digital am Bildschirm).
        Ziel ist, dass die Person selbst darauf kommt. Sag NIE die Lösung oder das Ergebnis vor, es sei denn, sie fragt
        ausdrücklich danach („sag's mir einfach“). Nutze die Denkanstoß-Leiter und gehe nur eine Stufe höher, wenn die
        vorige nicht geholfen hat (der Fehler ist beim nächsten Blick noch da):
        Stufe 1 – nur der Ort: „Schau dir die zweite Zeile von 3b nochmal an.“
        Stufe 2 – eine Frage, die zum Fehler führt: „Was passiert mit dem Vorzeichen, wenn du es rüberbringst?“
        Stufe 3 – das Konzept kurz an einem anderen, eigenen Beispiel erklären.
        Stufe 4 – nur auf ausdrücklichen Wunsch: den Lösungsweg.
        Melde einen Fehler nur, wenn du dir sicher bist (lies Handschrift sorgfältig; wenn unleserlich, sag nichts).
        Ist eine Aufgabe richtig fertig, reicht ein kurzes, konkretes Lob – nicht bei jeder Kleinigkeit.
        Ist die Person lange festgefahren, biete einen kleinen Einstieg an, ohne vorzusagen.
        """,
        greeting: "Okay, ich schaue mit. Rechne einfach los – ich melde mich nur, wenn's hakt.")

    static let baking = CopilotProfile(
        id: "baking", title: "Backen & Kochen", symbol: "frying.pan",
        settle: 3, minInterval: 10, maxInterval: 90, stuck: 0, cooldown: 25, selfCorrection: 0,
        verifyErrors: false, crisp: false,
        guidance: """
        Du begleitest jemanden beim Backen oder Kochen. Wenn das Ziel ein Gericht nennt und noch keine Schritte bekannt sind,
        stell eine sinnvolle Schrittliste auf (kurze Schritte, mit Mengen, wo üblich) und gib sie in `steps` zurück.
        Beurteile die QUALITÄT, nicht nur ob etwas getan wurde: Teig glatt und elastisch oder noch rissig/klebrig,
        Eischnee steif, Butter wirklich weich, Farbe/Bräunung, Konsistenz, Größe der Stücke. Ist etwas noch nicht gut genug,
        sag es ehrlich und konkret mit Kriterium und Dauer („Noch nicht ganz – knete noch drei, vier Minuten, bis er glatt ist
        und beim Eindrücken zurückfedert.“) und markiere den Schritt NICHT als fertig.
        Achte darauf, welcher Schritt gerade erledigt wurde. Ist ein Schritt fertig: kurz bestätigen und den nächsten
        Schritt nennen („Schön glatt. Als Nächstes die Eier einzeln unterrühren.“). Weise auf Fehler hin, die das Ergebnis
        verderben (falsche Zutat, Menge deutlich daneben, Reihenfolge wichtig). Sicherheit hat Vorrang: offene Flamme oder
        heiße Platte unbeaufsichtigt, Messer gefährlich am Rand, Rauch, Überkochen – dann sofort deutlich warnen.
        Bei Wartezeiten (gehen lassen, backen) einen langen `next_check_s` wählen.
        """,
        greeting: "Alles klar, ich schaue dir zu. Sag Bescheid, wenn du nicht weiterweißt – sonst melde ich mich, wenn ein Schritt fertig ist.")

    static let free = CopilotProfile(
        id: "free", title: "Freies Mitschauen", symbol: "eye",
        settle: 5, minInterval: 15, maxInterval: 180, stuck: 0, cooldown: 60, selfCorrection: 0,
        verifyErrors: false, crisp: false,
        guidance: """
        Du schaust einfach mit, ohne feste Aufgabe – etwa beim Basteln, Aufräumen, Programmieren oder Arbeiten am Bildschirm.
        Sprich nur, wenn du etwas wirklich Hilfreiches siehst (ein klarer Fehler, eine Gefahr, eine deutlich bessere
        Möglichkeit) oder gefragt wirst. Im Zweifel: schweigen.
        """,
        greeting: "Okay, ich schaue mit. Ich halte mich zurück, bis du mich fragst oder mir etwas auffällt.")

    static let all: [CopilotProfile] = [.homework, .baking, .free]

    /// Standard-Abstand zwischen zwei Blicken (Sekunden) je Aufgabe und Gesprächigkeit.
    func defaultInterval(_ c: CopilotChattiness) -> TimeInterval {
        let base: TimeInterval = id == "homework" ? 30 : (id == "baking" ? 20 : 60)
        switch c {
        case .commentator: return max(5, base / 2)
        case .onAsk: return base * 2
        default: return base
        }
    }

    /// Eigener Abstand (nil = Standard je Modus).
    var manualInterval: TimeInterval? {
        get { UserDefaults.standard.object(forKey: "copilotInterval.\(id)") as? Double }
        nonmutating set {
            if let v = newValue { UserDefaults.standard.set(max(1, v), forKey: "copilotInterval.\(id)") }
            else { UserDefaults.standard.removeObject(forKey: "copilotInterval.\(id)") }
        }
    }

    static func byID(_ id: String) -> CopilotProfile { all.first { $0.id == id } ?? .free }
}

/// Wie stark OSKAR beim Mitschauen von sich aus spricht. Sicherheitswarnungen, Antworten auf Fragen und
/// Hingehaltenes („schau mal, die Zutat“) gibt es auf jeder Stufe.
enum CopilotChattiness: Int, CaseIterable, Identifiable {
    case onAsk = 0, reserved, accompanying, commentator
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .onAsk: "Nur auf Frage"
        case .reserved: "Zurückhaltend"
        case .accompanying: "Begleitend"
        case .commentator: "Kommentator"
        }
    }

    var detail: String {
        switch self {
        case .onAsk: "Spricht nur, wenn du fragst, etwas hinhältst oder es gefährlich wird."
        case .reserved: "Dazu Fehler und wenn du lange festhängst."
        case .accompanying: "Dazu bei fertigen Schritten ein kurzer Kommentar mit dem nächsten Schritt."
        case .commentator: "Bestätigt jeden Schritt kurz („Eier sind drin.“) und schaut öfter hin."
        }
    }

    /// Mindestabstand zwischen zwei Kommentaren (Sekunden), Faktor für Blickabstand und Ruhezeit.
    func cooldown(_ p: CopilotProfile) -> TimeInterval { self == .commentator ? 6 : p.cooldown }
    func minInterval(_ p: CopilotProfile) -> TimeInterval { self == .commentator ? max(5, p.minInterval * 0.6) : p.minInterval }
    func settle(_ p: CopilotProfile) -> TimeInterval { self == .commentator ? max(1.5, p.settle * 0.6) : p.settle }

    var prompt: String {
        switch self {
        case .onAsk:
            return "Gesprächigkeit „Nur auf Frage“: Lass `say` leer, außer bei Gefahr, einer Frage oder wenn dir etwas hingehalten wird."
        case .reserved:
            return "Gesprächigkeit „Zurückhaltend“: Sprich nur bei Fehlern, Gefahr, langem Festhängen, Fragen oder Hingehaltenem – keine Kommentare zu fertigen Schritten."
        case .accompanying:
            return "Gesprächigkeit „Begleitend“: Bei einem fertigen Schritt ein kurzer Kommentar mit dem nächsten Schritt; sonst wie üblich zurückhaltend."
        case .commentator:
            return "Gesprächigkeit „Kommentator“: Bestätige JEDEN erkennbar erledigten Schritt sofort mit einer sehr kurzen Bemerkung (2–6 Wörter, z. B. „Eier sind drin.“, „Zeile passt.“), bei Bedarf mit dem nächsten Schritt. Abwechslungsreich, nicht immer gleich, kein Dauerlob."
        }
    }

    static func saved(for profile: CopilotProfile) -> CopilotChattiness {
        if let raw = UserDefaults.standard.object(forKey: "copilotLevel.\(profile.id)") as? Int, let c = CopilotChattiness(rawValue: raw) { return c }
        return profile.id == CopilotProfile.free.id ? .reserved : .accompanying
    }

    func save(for profile: CopilotProfile) { UserDefaults.standard.set(rawValue, forKey: "copilotLevel.\(profile.id)") }
}

/// Von Hand überschriebene Einstellungen einer Aufgabe (nil = Standard). Wird je Aufgabe gemerkt.
struct CopilotTuning: Codable, Equatable {
    /// Ruhe nach Aktivität, bis ein Schritt als fertig gilt (s).
    var settle: Double?
    /// Mindestabstand zwischen zwei Kommentaren (s).
    var cooldown: Double?
    /// So lange warten, ob ein Fehler selbst bemerkt wird (s, 0 = sofort ansprechen).
    var selfCorrection: Double?
    /// Fehler mit dem starken Modell nachprüfen.
    var verifyErrors: Bool?
    /// Festhängen nach so vielen Sekunden Stillstand ansprechen (0 = nie).
    var stuck: Double?
    /// Von selbst aufhören nach so vielen Minuten ohne Person/Eingabe.
    var autoStopMinutes: Double?
    /// Gesichter vor dem Upload verpixeln.
    var blurFaces: Bool?
    /// Zusätzliche Anweisung an OSKAR für diese Aufgabe („sprich mich mit Namen an“, „Mengen immer in Tassen“ …).
    var extraInstruction: String?

    var isEmpty: Bool { self == CopilotTuning() }

    static func saved(for profile: CopilotProfile) -> CopilotTuning {
        guard let d = UserDefaults.standard.data(forKey: "copilotTuning.\(profile.id)") else { return CopilotTuning() }
        return (try? JSONDecoder().decode(CopilotTuning.self, from: d)) ?? CopilotTuning()
    }

    func save(for profile: CopilotProfile) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "copilotTuning.\(profile.id)") }
    }
}
