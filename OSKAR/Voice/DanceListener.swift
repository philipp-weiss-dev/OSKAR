#if os(macOS)
import AppKit
import CoreAudio
import Observation

extension Prefs {
    /// Wie OSKAR tanzt (Einstellungen).
    static var danceStyle: DanceStyle {
        get { UserDefaults.standard.string(forKey: "danceStyle").flatMap(DanceStyle.init) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "danceStyle"); applyDance() }
    }
    static var danceSpecials: Bool {
        get { UserDefaults.standard.object(forKey: "danceSpecials") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "danceSpecials"); applyDance() }
    }
    static var danceColors: Bool {
        get { UserDefaults.standard.object(forKey: "danceColors") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "danceColors"); applyDance() }
    }
    static func applyDance() { SwarmSignal.shared.danceOptions = .init(style: danceStyle, specials: danceSpecials, colors: danceColors) }

    /// Zum echten Ton von Spotify und Apple Music tanzen (macOS 27, fragt nach Erlaubnis) – aus, bis man es einschaltet.
    static var danceToSound: Bool {
        get { UserDefaults.standard.bool(forKey: "danceToSound") }
        set { UserDefaults.standard.set(newValue, forKey: "danceToSound") }
    }
    /// Feineinstellung in Millisekunden zusätzlich zur gemeldeten Verzögerung (+ = später, für Bluetooth-Kopfhörer).
    static var danceOffset: Int {
        get { min(500, max(-200, UserDefaults.standard.integer(forKey: "danceOffset"))) }
        set { UserDefaults.standard.set(min(500, max(-200, newValue)), forKey: "danceOffset") }
    }
}

/// Lässt den Schwarm zum echten Ton tanzen: hört mit, solange Spotify oder Apple Music spielt und OSKAR zu sehen ist,
/// und reicht Klänge, Takt, Drop, Break und Gesang an den Schwarm weiter. Sonst ist der Abgriff ganz aus.
/// Welcher Song läuft, melden die Player von selbst (nur auf dem Mac) – daraus werden nur seine Moves bestimmt.
@MainActor
@Observable
final class DanceListener {
    static let shared = DanceListener()

    /// Für die Einstellungen: was gerade gehört wird oder woran es hängt.
    private(set) var status = ""

    static var available: Bool {
        #if canImport(MusicUnderstanding)
        if #available(macOS 27.0, *) { return true }
        #endif
        return false
    }

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Laufender Song laut Player; zählt hoch, damit die Schleife einen Wechsel bemerkt.
    @ObservationIgnored private var song: (seed: UInt64?, change: Int) = (nil, 0)

    private init() {
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { note in
                let i = note.userInfo
                guard i?["Player State"] as? String == "Playing", let title = i?["Name"] as? String else { return }
                let seed = SignatureMoves.seed(title: title, artist: i?["Artist"] as? String ?? "")
                MainActor.assumeIsolated { DanceListener.shared.nowPlaying(seed) }
            }
        }
    }

    /// Auch nach Pause und Weiterspielen gemeldet – neu ist nur ein anderer Song.
    private func nowPlaying(_ seed: UInt64) {
        if song.seed != seed { song = (seed, song.change + 1) }
    }

    /// Läuft beim Einschalten schon ein Song, einmal nachfragen – nur, wenn OSKAR den Player ohnehin steuern darf.
    @available(macOS 27.0, *)
    private nonisolated static func currentSong() async -> UInt64? {
        for id in MusicTap.players where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            let target = NSAppleEventDescriptor(bundleIdentifier: id)
            guard let d = target.aeDesc, AEDeterminePermissionToAutomateTarget(d, typeWildCard, typeWildCard, false) == noErr else { continue }
            let source = """
            with timeout of 2 seconds
            tell application id "\(id)"
            if player state is playing then return (name of current track) & linefeed & (artist of current track)
            end tell
            end timeout
            """
            guard let text = try? await MacScript.appleScript(source, timeout: 3), !text.isEmpty else { continue }
            let parts = text.components(separatedBy: "\n")
            return SignatureMoves.seed(title: parts[0], artist: parts.count > 1 ? parts[1] : "")
        }
        return nil
    }

    /// Beim Start und nach jeder Änderung des Schalters.
    func refresh() {
        Prefs.applyDance()
        guard Prefs.danceToSound, Self.available else {
            task?.cancel(); task = nil
            SwarmSignal.shared.danceSource = nil
            status = ""
            return
        }
        guard task == nil else { return }
        #if canImport(MusicUnderstanding)
        if #available(macOS 27.0, *) { task = Task { await self.run() } }
        #endif
    }

    #if canImport(MusicUnderstanding)
    @available(macOS 27.0, *)
    private func run() async {
        var tap: MusicTap?, ear: DanceEar?
        var output: AudioObjectID?
        var idle = 1000         // Runden ohne laufenden Player – am Anfang erst auf Musik warten
        var deaf = 0            // Runden, in denen etwas läuft, aber nur Stille ankommt
        var rebuilds = 0
        var analysis: Task<Void, Never>?
        var startedAt = 0.0, checkedAt = 0.0, analyzedAt = 0.0
        var seenSong = song.change
        var playing = false, visible = false, device: AudioObjectID?
        /// Abstand der langsamen Prüfungen (Player, Ausgabegerät, Anzeige); auf einen Break wird öfter geschaut.
        let slow = 0.25

        func close() {
            tap?.stop(); tap = nil; ear = nil
            analysis?.cancel(); analysis = nil
            SwarmSignal.shared.danceSource = nil
        }
        defer { close() }

        while !Task.isCancelled {
            let clock = Date.timeIntervalSinceReferenceDate
            // Zwischen zwei langsamen Prüfungen nur sehen, ob der Bass weggeblieben ist
            if let ear, clock - checkedAt < slow {
                if analysisDone { analysisDone = false; analysis = nil }
                if analysis == nil, ear.needsVerdict { analysis = analyze(ear, quick: true) }
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            checkedAt = clock
            visible = NSApp.occlusionState.contains(.visible)
            playing = MusicTap.playerIsRunning
            idle = playing && visible ? 0 : idle + 1
            // Kurze Lücken (Songwechsel, Fenster kurz verdeckt) überbrücken
            if idle > 40 {
                if tap != nil { close() }
                status = "Wartet auf Musik"
                rebuilds = 0
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            // Anderer Lautsprecher oder Kopfhörer → neu aufsetzen
            device = AudioProperty.defaultOutput
            if tap != nil, device != output { close(); rebuilds = 0 }

            if tap == nil {
                let fresh = MusicTap()
                do {
                    try fresh.prepare()
                    let e = DanceEar(rate: fresh.rate)
                    try fresh.start { samples, end in e.feed(samples, endsAt: end) }
                    SwarmSignal.shared.danceSource = { e.current }
                    tap = fresh; ear = e; output = device; deaf = 0; analyzedAt = 0
                    if song.seed == nil, let s = await Self.currentSong() { song.seed = song.seed ?? s }
                    if let s = song.seed { e.begin(seed: s) }
                    seenSong = song.change
                    startedAt = Date.timeIntervalSinceReferenceDate
                    status = "Hört zu …"
                    SpotifyService.log("Tanz: hört mit (\(Int(fresh.rate)) Hz, Verzögerung \(Int(MusicTap.outputDelay * 1000)) ms)")
                } catch {
                    status = "Mithören ging nicht: \(error.localizedDescription)"
                    SpotifyService.log("Tanz: \(status)")
                    try? await Task.sleep(for: .seconds(15))
                    continue
                }
            }

            if let ear {
                if seenSong != song.change { seenSong = song.change; ear.begin(seed: song.seed); analyzedAt = 0 }
                let now = Date.timeIntervalSinceReferenceDate
                let s = ear.current
                // Bis ein Bild zu sehen ist, vergehen selbst ein bis zwei Bildwechsel – so viel früher anfangen
                SwarmSignal.shared.danceDelay = max(0, MusicTap.outputDelay - 0.02 + Double(Prefs.danceOffset) / 1000)
                let audible = now - s.heardAt < DanceState.memory
                deaf = playing && !audible ? deaf + 1 : 0
                if audible { rebuilds = 0; status = Self.describe(s) }
                // Der Player spielt, hier kommt aber nur Stille an: nach dem Aufwachen von Bluetooth-Kopfhörern hilft neu
                // aufsetzen, ohne Erlaubnis hilft es nicht – daher nur dreimal
                if deaf > 32, now - startedAt > 8 {
                    status = "Kein Ton: Musik pausiert, oder OSKAR fehlt die Erlaubnis (Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme)."
                    if rebuilds < 3 { rebuilds += 1; close(); continue }
                }
                if analysisDone { analysisDone = false; analysis = nil }
                // Takt und Instrumente alle zweieinhalb Sekunden nachlernen, bis zum ersten Takt jede Sekunde
                if audible, analysis == nil, ear.available >= DanceEar.enough, now - analyzedAt > (s.grid == nil ? 1 : 2.5) {
                    analyzedAt = now
                    analysis = analyze(ear, quick: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    @ObservationIgnored private var analysisDone = false

    @available(macOS 27.0, *)
    private func analyze(_ ear: DanceEar, quick: Bool) -> Task<Void, Never> {
        Task {
            await Task.detached(priority: quick ? .userInitiated : .utility) { _ = await ear.analyze(quick: quick) }.value
            self.analysisDone = true
        }
    }
    #endif

    private static func describe(_ s: DanceState) -> String {
        guard let g = s.grid else { return "Hört zu, lernt den Takt …" }
        var parts = ["\(Int((60 / g.period).rounded())) BPM"]
        if s.drums > 0.3 { parts.append("Schlagzeug") }
        if s.bass > 0.3 { parts.append("Bass") }
        if s.vocals > 0.3 { parts.append("Gesang") }
        if s.breakAt != nil { parts.append("Break") }
        return "Tanzt mit: " + parts.joined(separator: " · ")
    }
}
#endif
