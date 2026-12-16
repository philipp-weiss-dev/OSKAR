import AVFoundation
import CoreLocation

/// Kurze, vorab berechnete Laute in OSKARs Stimme: „Hm, gute Frage.“, wenn das Nachdenken dauert, und ein leises „mhm“,
/// wenn der Nutzer länger erzählt. Vorab berechnet, damit sie ohne Verzögerung kommen; immer etwas anders, damit es nie
/// mechanisch klingt.
@MainActor
enum Fillers {
    enum Kind: CaseIterable { case think, task, backchannel }

    private static var cache: [Kind: [AVAudioPCMBuffer]] = [:]
    private static var cacheKey = ""
    private static var preparing = false
    private static var last: [Kind: Int] = [:]

    private static func phrases(_ kind: Kind, english: Bool) -> [String] {
        switch (kind, english) {
        case (.think, false): ["Hm, gute Frage.", "Hm, mal sehen.", "Moment.", "Hm, lass mich kurz überlegen.", "Okay, Moment."]
        case (.task, false): ["Mach ich.", "Klar, Moment.", "Okay, einen Moment.", "Gern."]
        case (.backchannel, false): ["Mhm.", "Hm.", "Ja."]
        case (.think, true): ["Hmm, good question.", "Let me see.", "One moment.", "Hmm, let me think."]
        case (.task, true): ["On it.", "Sure, one sec.", "Okay, one moment."]
        case (.backchannel, true): ["Mhm.", "Hm.", "Yeah."]
        }
    }

    /// Einmal pro Stimme und Sprache berechnen (im Hintergrund, blockiert nichts).
    static func prepare() {
        let english = Prefs.language.hasPrefix("en")
        let key = "\(Personas.activeVoiceID)|\(Prefs.language)|\(Prefs.speechRate)"
        guard key != cacheKey, !preparing else { return }
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            let lang = english ? "en-US" : "de-DE"
            var fresh: [Kind: [AVAudioPCMBuffer]] = [:]
            for kind in Kind.allCases {
                for p in phrases(kind, english: english) {
                    guard let raw = await SpeechOutput.shared.synthesize(p, emotion: nil, language: lang) else { continue }
                    // Nach dem Füllwort eine kurze Denkpause, dann kommt die Antwort
                    fresh[kind, default: []].append(SpeechOutput.polish(raw, endingWith: kind == .backchannel ? "," : "…"))
                }
            }
            cache = fresh
            cacheKey = key
        }
    }

    /// Ein Laut der Art – nie zweimal hintereinander derselbe.
    static func clip(_ kind: Kind) -> AVAudioPCMBuffer? {
        guard let all = cache[kind], !all.isEmpty else { prepare(); return nil }
        var i = Int.random(in: 0..<all.count)
        if all.count > 1, i == last[kind] { i = (i + 1) % all.count }
        last[kind] = i
        return all[i]
    }

    /// Passender Lückenfüller für die Anfrage: Auftrag → „Mach ich.“, Frage → „Hm, gute Frage.“
    static func clip(for request: String) -> AVAudioPCMBuffer? {
        clip(isTask(request) ? .task : .think)
    }

    static func isTask(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let verbs = ["stell", "setz", "spiel", "mach", "öffne", "schreib", "schick", "send", "erinner", "trag", "lösch", "notier",
                     "merk", "weck", "starte", "stopp", "pausier", "leg", "plane", "buch", "ruf", "such", "zeig", "bring",
                     "set ", "play", "open", "send", "remind", "add", "delete", "start", "stop", "call", "show", "find"]
        return verbs.contains { t.hasPrefix($0) } && !t.hasSuffix("?")
    }
}

/// Vorausdenken: Während der Nutzer noch spricht, schon holen, was er vermutlich gleich braucht –
/// ohne etwas zu verändern (nur lesen, nur vorwärmen). Spart beim eigentlichen Antworten Sekunden.
@MainActor
enum Speculation {
    private static var lastText = ""

    static func prefetch(_ text: String) {
        guard Prefs.speculate, text != lastText else { return }
        lastText = text
        let t = text.lowercased()
        // Wetter: Standort und Vorhersage dauern am längsten – schon mal holen (landet im Zwischenspeicher)
        if t.range(of: #"\b(wetter|regen|regnet|sonne|sonnig|schnee|temperatur|grad|warm|kalt|regenschirm|jacke|weather|rain|sunny|umbrella)\b"#,
                   options: .regularExpression) != nil {
            Task {
                guard let loc = await LocationService.shared.current() else { return }
                _ = try? await WeatherService.report(for: loc)
            }
        }
    }
}
