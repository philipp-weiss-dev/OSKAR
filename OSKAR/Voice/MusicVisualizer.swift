import Foundation

/// Lässt den Schwarm zur Stimmung des laufenden Spotify-Songs passend bewegen:
/// entspannter Song → entspannte Wolke, schneller Song → wild wirbelnde Wolke, edler Song → elegant gleitend.
/// Schlägt ein Song mittendrin um (Drop, Break), tanzt der Schwarm den Abschnitt, der gerade läuft.
///
/// Stimmung und Verlauf bestimmt das gerade verfügbare Modell anhand von Titel und Interpret – mit Spotifys
/// Abschnitten, falls verfügbar (einmal pro Song, danach gemerkt). Kein Mikrofon nötig – funktioniert auch mit Kopfhörern.
/// Beobachtet alle paar Sekunden, ob und welcher Song läuft und wo (auch nach „nächster Song“, Spulen oder Pause in Spotify).
@MainActor
final class MusicVisualizer {
    static let shared = MusicVisualizer()

    private var watchTask: Task<Void, Never>?
    /// Wartepause der Beobachtung – ein Anstoß bricht sie ab, damit früher nachgesehen wird.
    private var sleeper: Task<Void, Never>?
    /// Zeitpunkt des letzten noch nicht abgearbeiteten Anstoßes (Song gestartet/gewechselt).
    private var nudgedAt: Date?
    /// Zählt Abfragen und Pausen hoch – Antworten einer älteren Abfrage werden verworfen.
    private var pollGen = 0
    private var currentURI: String?

    private init() {}

    /// Nach Start/Fortsetzen/Wechsel eines Songs aufrufen.
    func songStarted() {
        guard watchTask == nil else {
            // Beobachtung läuft schon → nicht bis zur nächsten Runde warten, sondern gleich nachsehen
            // (Spotify braucht nach „weiter“/„zurück“ einen Moment, bis Song und Position stimmen).
            // Nur die Beobachtungsschleife fragt ab – so überholen sich nie zwei Abfragen, und eine laufende
            // Einordnung wird nicht abgebrochen.
            nudgedAt = Date()
            sleeper?.cancel()
            return
        }
        watchTask = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self else { return }
                if await self.poll() {
                    misses = 0
                } else {
                    misses += 1
                    // länger nichts → Beobachten beenden (startet beim nächsten Song wieder) –
                    // außer, während der Abfrage kam gerade ein Anstoß
                    if misses >= 6 && self.nudgedAt == nil { self.watchTask = nil; return }
                }
                await self.rest()
            }
        }
    }

    /// Bis zur nächsten Abfrage warten: 5 s, nach einem Anstoß nur bis 1,2 s danach.
    private func rest() async {
        var until = Date().addingTimeInterval(5)
        while true {
            if let n = nudgedAt {
                until = min(until, n.addingTimeInterval(1.2))
                nudgedAt = nil
            }
            let wait = until.timeIntervalSinceNow
            guard wait > 0, !Task.isCancelled else { return }
            let s = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
            sleeper = s
            await s.value
            sleeper = nil
        }
    }

    /// Einmal nachsehen, was läuft. `false`, wenn nichts spielt.
    private func poll() async -> Bool {
        let signal = SwarmSignal.shared
        pollGen += 1
        let gen = pollGen
        let state = await SpotifyService.playbackState()
        // Inzwischen pausiert (oder neuer abgefragt) → diese Antwort ist veraltet
        guard gen == pollGen else { return true }
        guard let st = state, st.playing, let uri = st.uri else {
            signal.musicTimeline = nil
            signal.songPosition = nil
            currentURI = nil
            return false
        }
        TasteProfile.heard(uri: uri, name: st.name, artist: st.artist)
        let changed = uri != currentURI
        if changed {
            currentURI = uri
            // Abschnitte des alten Songs passen nicht zur neuen Position → bis zur Einordnung nur dessen Gesamtstimmung
            signal.musicTimeline = signal.musicTimeline.map { MoodTimeline(single: $0.overall) }
        }
        // Takt-Uhr und Abschnitt nachführen: Songposition + Zeitpunkt der Messung (auch nach Vor-/Zurückspulen).
        // Winzige Korrekturen der Hochrechnung übergehen, sonst springt der Schwarm an einer Grenze kurz hin und her.
        if let pos = st.progress {
            let now = Date()
            let guess = signal.songPosition.map { $0.seconds + now.timeIntervalSince($0.at) }
            if changed || guess.map({ abs($0 - pos) > 0.35 }) ?? true { signal.songPosition = (pos, now) }
        }
        if changed {
            let timeline = Prefs.musicVisualizer
                ? await SongMoodClassifier.timeline(uri: uri, name: st.name, artist: st.artist, duration: st.duration) : nil
            // Song kann inzwischen gewechselt haben oder pausiert sein; eine abgebrochene Einordnung
            // nicht als „unbekannt“ merken, sondern bei der nächsten Abfrage neu versuchen
            if Task.isCancelled {
                if currentURI == uri { currentURI = nil }
            } else if currentURI == uri && gen == pollGen {
                signal.musicTimeline = timeline
                SpotifyService.log("Song-Stimmung „\(st.name)“: \(timeline?.label ?? "unbekannt")")
            }
        }
        return true
    }

    /// Musik wurde pausiert.
    func songStopped() {
        nudgedAt = nil
        pollGen += 1
        SwarmSignal.shared.musicTimeline = nil
        SwarmSignal.shared.songPosition = nil
        currentURI = nil
    }
}
