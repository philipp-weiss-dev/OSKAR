#if os(macOS)
import Foundation

extension Prefs {
    private static var hd: UserDefaults { .standard }

    /// Gesprächsmodus über Haru (Full-Duplex, lokal) statt der klassischen Hören-Antworten-Schleife.
    static var haruEnabled: Bool {
        get { hd.bool(forKey: "haru.enabled") }
        set { hd.set(newValue, forKey: "haru.enabled") }
    }
    /// Ordner des geklonten Haru-Repos (darin haru_mlx/ mit .venv).
    static var haruPath: String {
        get {
            let s = hd.string(forKey: "haru.path") ?? ""
            return s.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Haru").path : s
        }
        set { hd.set(newValue, forKey: "haru.path") }
    }
    /// 8-Bit-Modell: weniger Speicher, schnellere Schritte. Standard an (16-GB-Macs).
    static var haruInt8: Bool {
        get { hd.object(forKey: "haru.int8") as? Bool ?? true }
        set { hd.set(newValue, forKey: "haru.int8") }
    }
    /// Eigene Stimmprobe (3 s – 3 min, eine Person). Leer = OSKARs eigene Stimme.
    static var haruVoicePath: String {
        get { hd.string(forKey: "haru.voice") ?? "" }
        set { hd.set(newValue, forKey: "haru.voice") }
    }
    /// Guidance (1.0–2.0): höher = folgt Charakter und Stimme enger.
    static var haruGuidance: Double {
        get { (hd.object(forKey: "haru.guidance") as? Double).map { min(2, max(1, $0)) } ?? 1.5 }
        set { hd.set(min(2, max(1, newValue)), forKey: "haru.guidance") }
    }
    /// So viele Sekunden ohne ein Wort vom Nutzer, dann endet das Gespräch.
    static var haruSilenceTimeout: Double {
        get { (hd.object(forKey: "haru.silence") as? Double).map { min(600, max(15, $0)) } ?? 60 }
        set { hd.set(min(600, max(15, newValue)), forKey: "haru.silence") }
    }
    /// Server bleibt so viele Minuten nach dem Gespräch warm, dann wird er beendet (Speicher frei).
    static var haruIdleMinutes: Int {
        get { hd.object(forKey: "haru.idle") != nil ? min(120, max(1, hd.integer(forKey: "haru.idle"))) : 10 }
        set { hd.set(min(120, max(1, newValue)), forKey: "haru.idle") }
    }
    /// Haru als Mund, OSKAR als Kopf: Aufträge im Gespräch erledigt OSKAR im Hintergrund, Haru sagt das Ergebnis
    /// in eigener Stimme – das Gespräch läuft weiter. Braucht den OSKAR-Patch (Tools/haru/setup.sh), sonst übernimmt OSKAR wie bisher.
    static var haruHybrid: Bool {
        get { hd.object(forKey: "haru.hybrid") as? Bool ?? true }
        set { hd.set(newValue, forKey: "haru.hybrid") }
    }
    /// Haru eröffnet das Gespräch selbst (wie ein Gegenüber, das „Na, was gibt's?“ sagt).
    static var haruSpeakFirst: Bool {
        get { hd.object(forKey: "haru.speakFirst") as? Bool ?? true }
        set { hd.set(newValue, forKey: "haru.speakFirst") }
    }
}
#endif
