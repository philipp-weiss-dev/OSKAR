import AVFoundation
import Foundation

/// Ehrliche Unsicherheit: Das Modell markiert Sätze, bei denen es wirklich unsicher ist, mit „[unsicher]“ (und selten
/// ausdrücklich Sicheres mit „[sicher]“). Die Marke wird nie gezeigt oder vorgelesen – sie macht nur hör- und sichtbar,
/// was der Satz ohnehin in Worten sagt: kurzes Zögern davor, etwas langsamere Stimme, weniger gesammelter Schwarm.
/// Eine Marke gilt für den Satz, an dem sie steht, nicht für den Rest der Antwort (anders als Emotions-Tags).
enum Certainty: Equatable, Sendable {
    case unsure, sure

    /// Schreibweisen der Marke (Deutsch + Englisch, ohne Klammern).
    static func from(tag: String) -> Certainty? {
        switch tag.lowercased().trimmingCharacters(in: .whitespaces) {
        case "unsicher", "nicht sicher", "unsicherheit", "unsure", "uncertain", "not sure": .unsure
        case "sicher", "ganz sicher", "sure", "certain": .sure
        default: nil
        }
    }

    // MARK: - Prompt

    /// Regel für die System-Prompts – steht hinter `Emotion.promptHint`.
    static var promptBlock: String {
        guard Prefs.showCertainty else { return "" }
        return """
        Unsicherheit: Zusätzlich zu den Emotions-Tags gibt es [unsicher] und [sicher], immer am Satzanfang; sie gelten nur für diesen einen Satz. \
        Setze [unsicher] nur, wenn du wirklich unsicher bist (lückenhafte Erinnerung, Schätzung, widersprüchliche Angaben, Vermutung über Absichten) – \
        nie aus Höflichkeit und nie als Stilmittel. Sag im selben Satz mit Worten, WAS daran unsicher ist, \
        z. B. „[unsicher] Eröffnet wurde es, glaube ich, 1987 – beim Jahr bin ich mir nicht sicher.“. \
        Was ein Werkzeug geliefert hat (Termine, Wetter, Wecker, gelesene Seiten) oder der Nutzer selbst gesagt hat, ist sicher: kein [unsicher]. \
        Lässt sich etwas mit einem Werkzeug nachsehen, sieh nach, statt unsicher zu antworten. \
        [sicher] brauchst du fast nie – nur, um etwas nach einer Unsicherheit klar abzugrenzen. Das meiste bleibt ohne Marke.
        """
    }

    // MARK: - Stimme

    /// Sprechtempo relativ zum normalen (Thorsten und Apple-Stimmen).
    var pace: Float { self == .unsure ? 0.94 : 1 }

    /// Kurzes Innehalten vor einem unsicheren Satz.
    static let hesitationMs = 240

    /// Die eigene Stimme hat keinen Tempo-Regler – dort klingt Unsicheres über eine ruhigere, gedämpftere Vorlage zögernd.
    /// Ausdrücklich gesetzte Gefühle bleiben; nur „begeistert unsicher“ gibt es nicht.
    func cloneEmotion(_ e: Emotion?) -> Emotion? {
        guard self == .unsure else { return e }
        switch e ?? .neutral {
        case .neutral: return .ruhe
        case .begeistert: return .neugierig
        default: return e
        }
    }

    /// Stille vor die Rede setzen (das Zögern). Bei unerwartetem Format unverändert.
    static func hesitate(_ speech: AVAudioPCMBuffer, ms: Int = hesitationMs) -> AVAudioPCMBuffer {
        let n = Int(speech.frameLength), lead = Int(speech.format.sampleRate * Double(ms) / 1000)
        guard n > 0, lead > 0, speech.format.channelCount == 1, let s = speech.floatChannelData?[0],
              let out = AVAudioPCMBuffer(pcmFormat: speech.format, frameCapacity: AVAudioFrameCount(n + lead)),
              let d = out.floatChannelData?[0] else { return speech }
        d.update(repeating: 0, count: lead)
        (d + lead).update(from: s, count: n)
        out.frameLength = AVAudioFrameCount(n + lead)
        return out
    }

    // MARK: - Schwarm

    /// Dem Schwarm zeigen, solange der Satz klingt. Läuft von selbst ab.
    @MainActor func show(for seconds: Double) {
        guard Prefs.showCertainty else { return }
        switch self {
        case .unsure: SwarmSignal.shared.setCertainty(0.35, hold: seconds)
        case .sure: SwarmSignal.shared.setCertainty(1, hold: seconds)
        }
    }

    /// Antwort nur im Chat (nicht vorgelesen): enthält sie etwas Unsicheres, zeigt der Schwarm es kurz.
    @MainActor static func showInChat(_ answer: String) {
        if EmotionText(answer).certainty.contains(where: { $0.value == .unsure }) { Certainty.unsure.show(for: 5) }
    }

    // MARK: - Aufteilen in Sprechstücke

    /// Was für ein Sprechstück gilt.
    struct Cue: Equatable {
        var value: Certainty
        /// UTF-16-Position im Stück, ab der es gilt (0 = ganzes Stück).
        var offset = 0
        /// Beginnt das Stück mit der Marke? Dann davor kurz zögern (nicht bei der Fortsetzung eines geteilten Satzes).
        var hesitates = false
    }

    /// Marken eines Stücks (Positionen wie in `EmotionText.plain`, `lead` = führende Leerzeichen darin) → was für es gilt.
    /// `carried`: Das vorige Stück endete mitten in einem unsicheren Satz.
    static func cue(_ marks: [(offset: Int, value: Certainty)], lead: Int, carried: Bool) -> Cue? {
        if carried { return Cue(value: .unsure) }
        if let m = marks.first(where: { $0.value == .unsure }) {
            let at = max(0, m.offset - lead)
            return Cue(value: .unsure, offset: at, hesitates: at == 0)
        }
        return marks.first.map { Cue(value: $0.value, offset: max(0, $0.offset - lead)) }
    }

    /// Reicht die Unsicherheit ins nächste Stück (Satz am Komma geteilt, oder Marke stand allein vor einer Pause)?
    static func carries(piece: String, marks: [(offset: Int, value: Certainty)], carried: Bool) -> Bool {
        guard (marks.last?.value ?? (carried ? .unsure : .sure)) == .unsure else { return false }
        guard let at = lastVisible(piece[...], keepNewlines: true) else { return true }
        // „Am 3.“ | „Oktober …“: am Punkt geteilt, aber der Satz geht weiter
        return !sentenceEnds.contains(piece[at]) || abbreviation(before: at, in: piece[...])
    }

    /// Ende eines Sprechstücks so vorziehen, dass ein unsicherer Satz möglichst allein steht – sonst klänge der sichere Satz
    /// davor oder danach genauso zögernd. `end` ist das Ergebnis von `SpeechOutput.cut`; es wird nie nach hinten verschoben.
    /// `minimum`: kürzere Stücke (sichtbare Zeichen) lohnen nicht – dann bleibt alles zusammen.
    static func partEnd(_ text: Substring, end: String.Index, minimum: Int, carried: Bool) -> String.Index {
        var i = text.startIndex
        var visible = 0                        // sichtbare Zeichen im laufenden Abschnitt
        var unsure = carried
        /// Anfang der Marken, die direkt vor der aktuellen Stelle stehen („[freude] [unsicher] …“ gehört zusammen).
        var tagRun: String.Index?
        var last: Character?                   // letztes sichtbares Zeichen (Zeilenumbruch zählt)
        while i < end {
            let c = text[i]
            if c == "[", let t = tag(at: i, in: text), t.end <= end {
                if let value = from(tag: t.name) {
                    let cutAt = tagRun ?? i
                    if visible >= minimum, last.map(sentenceEnds.contains) ?? false { return cutAt }
                    // Marke steht vorn (oder der Text davor ist zu kurz zum Abtrennen)
                    unsure = value == .unsure
                }
                tagRun = tagRun ?? i
                i = t.end
                continue
            }
            let next = text.index(after: i)
            if c == "\n" || !c.isWhitespace {
                if !closers.contains(c) { last = c }
                tagRun = nil
            }
            if !c.isWhitespace { visible += 1 } else if visible > 0 { visible += 1 }
            // Ende des unsicheren Satzes, und danach kommt im selben Stück noch Text
            if unsure, visible >= minimum, sentenceEnds.contains(c) {
                var after = next
                while after < end, closers.contains(text[after]) { after = text.index(after: after) }
                if after < end, c == "\n" || (text[after].isWhitespace && !abbreviation(before: i, in: text)),
                   lastVisible(text[after..<end], keepNewlines: false) != nil {
                    return after
                }
            }
            i = next
        }
        return end
    }

    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…", "\n"]
    /// Schließende Zeichen hinter dem Satzende („… weg.“ / „(ungefähr.)“).
    private static let closers: Set<Character> = ["“", "”", "\"", "»", "«", ")", "*", "_"]

    /// „[…]“ an dieser Stelle (kein Markdown-Link, keine Zeilenumbrüche, höchstens 40 Zeichen).
    private static func tag(at i: String.Index, in text: Substring) -> (name: String, end: String.Index)? {
        var j = text.index(after: i), n = 0
        while j < text.endIndex, n < 40 {
            if text[j] == "]" {
                let after = text.index(after: j)
                if after < text.endIndex, text[after] == "(" { return nil }
                return (String(text[text.index(after: i)..<j]), after)
            }
            if text[j] == "\n" || text[j] == "[" { return nil }
            j = text.index(after: j); n += 1
        }
        return nil
    }

    /// Punkt nach Ziffer („3. Oktober“) oder einzelnem Buchstaben („z. B.“) ist kein Satzende.
    private static func abbreviation(before dot: String.Index, in text: Substring) -> Bool {
        guard text[dot] == ".", dot > text.startIndex else { return false }
        let p = text.index(before: dot)
        if text[p].isNumber { return true }
        guard text[p].isLetter else { return false }
        return p == text.startIndex || !text[text.index(before: p)].isLetter
    }

    /// Letztes sichtbares Zeichen, Marken in Klammern übersprungen (nil = nichts zu sprechen).
    private static func lastVisible(_ text: Substring, keepNewlines: Bool) -> String.Index? {
        var i = text.startIndex, last: String.Index?
        while i < text.endIndex {
            if text[i] == "[", let t = tag(at: i, in: text) { i = t.end; continue }
            if (!text[i].isWhitespace && !closers.contains(text[i])) || (keepNewlines && text[i] == "\n" && last != nil) { last = i }
            i = text.index(after: i)
        }
        return last
    }
}

extension Prefs {
    /// Unsicherheit hör- und sichtbar machen (die Marken werden auch ausgeschaltet nie gezeigt oder vorgelesen).
    static var showCertainty: Bool {
        get { UserDefaults.standard.object(forKey: "showCertainty") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showCertainty") }
    }
}
