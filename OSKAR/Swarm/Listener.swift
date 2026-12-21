import Foundation
import NaturalLanguage

/// Wie ein aufmerksamer Zuhörer: reagiert schon während der Nutzer spricht sichtbar auf das Gesagte
/// (Mitgefühl, Freude, Staunen), nickt an Pausen und holt am Ende Luft – alles lokal, ohne Modell.
@MainActor
enum Listener {
    private static var shown: Emotion = .neutral
    private static var shownAt = Date.distantPast
    private static var lastText = ""

    /// Neuer Zwischentext der Erkennung. Nur deutliche Stimmungen zählen; ruhig bleiben ist der Normalfall.
    static func heard(_ text: String) {
        guard text != lastText else { return }
        lastText = text
        guard let e = mood(of: text), e != shown || Date().timeIntervalSince(shownAt) > 3 else { return }
        guard Date().timeIntervalSince(shownAt) > 1.2 || e != shown else { return }
        shown = e
        shownAt = Date()
        SwarmSignal.shared.feel(e, hold: 4)
        MoodState.userFelt(e)
    }

    /// Zuhören beginnt neu.
    static func reset() {
        shown = .neutral
        lastText = ""
    }

    /// Stimmung des zuletzt Gesagten (etwa die letzten zwölf Wörter): erst Schlüsselwörter, dann Apples Stimmungswert.
    static func mood(of text: String) -> Emotion? {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let recent = words.suffix(12)
        let joined = " " + recent.joined(separator: " ") + " "
        func any(_ list: [String]) -> Bool { list.contains { joined.contains(" " + $0) } }
        if any(["gestorben", "verstorben", "tot ", "beerdigung", "trauer", "vermisse", "verloren hab", "schluss gemacht", "getrennt",
                "died", "passed away", "funeral", "miss him", "miss her", "broke up"]) { return .traurig }
        if any(["krank", "unfall", "krankenhaus", "notaufnahme", "angst", "sorge", "sorgen", "panik", "stress", "überfordert",
                "kaputt", "gekündigt", "schmerzen", "sick", "accident", "hospital", "worried", "scared", "anxious"]) { return .besorgt }
        if any(["stell dir vor", "rate mal", "krass", "unglaublich", "du glaubst nicht", "wahnsinn", "guess what", "you won't believe",
                "unbelievable"]) { return .ueberrascht }
        if any(["bestanden", "geschafft", "befördert", "verlobt", "hochzeit", "schwanger", "baby", "freu mich", "freue mich",
                "endlich", "gewonnen", "super", "großartig", "wunderbar", "glücklich", "passed", "got the job", "engaged",
                "so happy", "amazing", "awesome"]) { return .freude }
        // Apples Stimmungswert für den Rest (nur bei deutlichem Ausschlag)
        guard recent.count >= 4 else { return nil }
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        let snippet = recent.joined(separator: " ")
        tagger.string = snippet
        let (tag, _) = tagger.tag(at: snippet.startIndex, unit: .paragraph, scheme: .sentimentScore)
        guard let score = tag.flatMap({ Double($0.rawValue) }) else { return nil }
        if score <= -0.6 { return .besorgt }
        if score >= 0.7 { return .freude }
        return nil
    }

    /// Wie tief vor der Antwort Luft geholt wird: offene Fragen („warum“, „erklär mal“) bekommen längere Antworten.
    static func breathDepth(for question: String) -> Float {
        let t = question.lowercased()
        let open = ["warum", "wieso", "weshalb", "wie funktioniert", "erklär", "erzähl", "was hältst", "was denkst", "was meinst",
                    "wie findest", "why", "how does", "explain", "tell me", "what do you think"]
        if open.contains(where: { t.contains($0) }) { return 0.9 }
        let w = ["was", "wie", "wo", "wann", "wer", "welche", "what", "how", "where", "when", "who", "which"]
        if t.hasSuffix("?") || w.contains(where: { t.hasPrefix($0 + " ") }) { return 0.6 }
        return 0.3
    }
}
