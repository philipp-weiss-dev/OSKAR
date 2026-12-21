import Foundation

/// Gesprächstakt: misst, wie schnell OSKAR reagiert, wie lange der Nutzer mitten im Satz Pausen macht
/// und wie schnell er spricht – damit OSKAR sich anpasst wie ein Gesprächspartner.
@MainActor
enum TurnTiming {
    // MARK: Reaktionszeit

    /// Letzte Änderung der Erkennung = ungefähr das Ende der letzten Silbe.
    private static var lastSpeech: Date?
    private static var endpoint: Date?
    private static var firstToken: Date?
    private static var turnOpen = false
    /// Sprechende → erster Ton der letzten Runden (Sekunden).
    private(set) static var recent: [Double] = []

    static var average: Double? { recent.isEmpty ? nil : recent.reduce(0, +) / Double(recent.count) }

    /// Kurzer Text für die Einstellungen.
    static var summary: String {
        guard let avg = average else { return "Noch keine Messung – einmal im Gesprächsmodus reden." }
        let best = recent.min() ?? avg
        return String(format: "Ø %.1f s bis zum ersten Ton (beste %.1f s, %d Runden)", avg, best, recent.count)
    }

    /// Die Erkennung hat neuen Text geliefert.
    static func userSpoke(_ text: String) {
        let now = Date()
        if let last = lastSpeech, turnOpen {
            let gap = now.timeIntervalSince(last)
            if gap > 0.25 && gap < 3 { notePause(gap) }
        }
        lastSpeech = now
        turnOpen = true
        noteWords(text, at: now)
    }

    /// Zuhören ist beendet – jetzt läuft die Uhr bis zum ersten Ton.
    static func turnEnded() {
        endpoint = Date()
        firstToken = nil
        turnOpen = false
        finishUtterance()
    }

    static func firstTokenArrived() {
        if firstToken == nil, endpoint != nil { firstToken = Date() }
    }

    /// OSKAR ist zu hören (erster Ton der Runde – Füllwort, Antwort oder Rückmeldung).
    static func soundStarted(_ what: String) {
        guard let end = endpoint else { return }
        endpoint = nil
        let now = Date()
        let speechEnd = lastSpeech.map { min($0, end) } ?? end
        let total = now.timeIntervalSince(speechEnd)
        guard total < 30 else { return }
        recent.append(total)
        if recent.count > 20 { recent.removeFirst() }
        let token = firstToken.map { String(format: ", erstes Wort vom Modell %.2f s", $0.timeIntervalSince(end)) } ?? ""
        SpotifyService.log(String(format: "Takt: Sprechende → Endpunkt %.2f s, → erster Ton %.2f s (%@)%@",
                                  end.timeIntervalSince(speechEnd), total, what, token))
    }

    // MARK: Pausen des Nutzers

    /// Pausen mitten im Redezug (Sekunden) – wer länger nachdenkt, bekommt mehr Zeit, bevor OSKAR einsetzt.
    private static var pauses: [Double] = UserDefaults.standard.array(forKey: "turn.pauses") as? [Double] ?? []

    private static func notePause(_ gap: Double) {
        pauses.append(gap)
        if pauses.count > 40 { pauses.removeFirst(pauses.count - 40) }
        UserDefaults.standard.set(pauses, forKey: "turn.pauses")
    }

    /// Typische längere Denkpause des Nutzers (80. Perzentil), nil solange zu wenig gemessen.
    static var typicalPause: Double? {
        guard pauses.count >= 6 else { return nil }
        let s = pauses.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * 0.8))]
    }

    // MARK: Sprechtempo

    private static var utteranceStart: Date?
    private static var utteranceWords = 0
    /// Gemessenes Sprechtempo des Nutzers (Wörter pro Sekunde), geglättet.
    private static var userRate: Double = UserDefaults.standard.object(forKey: "turn.rate") as? Double ?? 0

    private static func noteWords(_ text: String, at now: Date) {
        if utteranceStart == nil { utteranceStart = now }
        utteranceWords = text.split(whereSeparator: { $0.isWhitespace }).count
    }

    // MARK: Lautstärke des Nutzers (für leises Mitgehen: flüstert er, wird OSKAR leiser)
    private static var loudSum: Double = 0, loudCount = 0
    /// Üblicher Abstand der Stimme zum Grundrauschen (dB), langsam gelernt.
    private static var loudBase: Double = UserDefaults.standard.object(forKey: "turn.loud") as? Double ?? 0
    /// Wie viel lauter (+) oder leiser (−) als gewohnt der Nutzer zuletzt sprach (dB).
    private(set) static var lastLoudness: Double = 0

    /// Pegel über dem Rauschen, während der Nutzer spricht.
    static func noteLoudness(_ db: Double) {
        loudSum += db
        loudCount += 1
    }

    private static func finishLoudness() {
        defer { loudSum = 0; loudCount = 0 }
        guard loudCount >= 20 else { return }
        let avg = loudSum / Double(loudCount)
        if loudBase == 0 { loudBase = avg }
        lastLoudness = max(-15, min(15, avg - loudBase))
        loudBase = loudBase * 0.9 + avg * 0.1
        UserDefaults.standard.set(loudBase, forKey: "turn.loud")
    }

    /// Lautstärke der eigenen Stimme: leise angesprochen → leiser antworten (bis −28 %), laut → etwas lauter (+8 %).
    static var volumeFactor: Double {
        guard Prefs.mirrorVoice else { return 1 }
        return min(1.08, max(0.72, 1 + lastLoudness * 0.022))
    }

    /// Ausdruck der eigenen Stimme: aufgeregt (laut, schnell) → lebhafter, ruhig → gedämpfter (Chatterbox ±0,07).
    static var energyOffset: Double {
        guard Prefs.mirrorVoice else { return 0 }
        return max(-0.07, min(0.07, lastLoudness / 6 * 0.04 + (lastRate > 0 && userRate > 0 ? (lastRate / userRate - 1) * 0.12 : 0)))
    }
    private static var lastRate: Double = 0

    private static func finishUtterance() {
        finishLoudness()
        defer { utteranceStart = nil; utteranceWords = 0 }
        guard let start = utteranceStart, let end = lastSpeech, utteranceWords >= 6 else { return }
        let seconds = end.timeIntervalSince(start)
        guard seconds > 1.5 else { return }
        // Erste Erkennung kommt erst nach dem ersten Wort – grob ausgleichen
        let rate = Double(utteranceWords) / (seconds + 0.4)
        guard rate > 0.8, rate < 6 else { return }
        lastRate = rate
        userRate = userRate == 0 ? rate : userRate * 0.8 + rate * 0.2
        UserDefaults.standard.set(userRate, forKey: "turn.rate")
    }

    /// Faktor fürs eigene Sprechtempo: leicht in Richtung des Nutzers (±7 %). Normal ≈ 2,6 Wörter/s.
    static var tempoFactor: Double {
        guard Prefs.mirrorTempo, userRate > 0 else { return 1 }
        return min(1.07, max(0.93, pow(userRate / 2.6, 0.3)))
    }
}
