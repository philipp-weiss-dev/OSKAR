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

    static func byID(_ id: String) -> CopilotProfile { all.first { $0.id == id } ?? .free }
}
