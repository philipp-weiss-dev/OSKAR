#if os(macOS)
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import Observation

/// Fotos unbekannter Personen am Mac (während man weg ist) – lokal, höchstens die 20 neuesten.
/// Auf Wunsch geht das Foto per iMessage sofort ans eigene iPhone.
@MainActor
@Observable
final class StrangerPhotos {
    static let shared = StrangerPhotos()
    nonisolated static let keep = 20
    nonisolated private static let prefix = "fremd-"

    /// Neueste zuerst.
    private(set) var photos: [URL] = []

    private init() { reload() }

    /// Application Support/OSKAR/Strangers – privat, mit Dateischutz.
    nonisolated static var folder: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/Strangers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// ~/Bilder/OSKAR – nur für das Verschicken. „Nachrichten“ läuft in einer Sandbox und darf Dateien aus fremden
    /// App-Ordnern (Application Support einer anderen App, temporäre Ordner) oft nicht lesen: Das AppleScript meldet
    /// dann Erfolg, die Nachricht bleibt aber „Nicht zugestellt“. Aus dem Bilder-Ordner klappt es.
    nonisolated static var shareFolder: URL {
        let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func reload() { photos = Self.list(Self.folder) }

    /// Speichert das Foto als JPEG. `share`: zusätzlich eine Kopie für „Nachrichten“ (ohne Dateischutz, damit
    /// Nachrichten sie auch bei gesperrtem Bildschirm lesen kann). Geschrieben wird beides aus dem Speicher – die
    /// geschützte Datei muss dafür nicht wieder gelesen werden.
    func save(_ image: CGImage, at date: Date, share: Bool) async -> (url: URL?, shareURL: URL?) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "\(Self.prefix)\(f.string(from: date)).jpg"
        let result: (URL?, URL?) = await Task.detached(priority: .userInitiated) {
            guard let data = Self.jpeg(image) else { return (nil, nil) }
            let url = Self.folder.appendingPathComponent(name)
            var saved: URL?, shared: URL?
            do { try data.write(to: url, options: [.atomic, .completeFileProtection]); saved = url }
            catch { await SpotifyService.log("Anwesenheit: Foto nicht gespeichert – \(error.localizedDescription)") }
            if share {
                let copy = Self.shareFolder.appendingPathComponent(name)
                do { try data.write(to: copy, options: .atomic); shared = copy }
                catch { await SpotifyService.log("Anwesenheit: Foto-Kopie für Nachrichten fehlgeschlagen – \(error.localizedDescription)") }
            }
            Self.prune(Self.folder)
            Self.prune(Self.shareFolder)
            return (saved, shared)
        }.value
        reload()
        return result
    }

    /// Löscht alle Fotos (auch die Kopien für Nachrichten).
    func deleteAll() {
        for dir in [Self.folder, Self.shareFolder] {
            for url in Self.list(dir) { try? FileManager.default.removeItem(at: url) }
        }
        reload()
        SpotifyService.log("Anwesenheit: Fotos unbekannter Personen gelöscht")
    }

    func revealInFinder() {
        if let first = photos.first {
            NSWorkspace.shared.activateFileViewerSelecting([first])
        } else {
            NSWorkspace.shared.open(Self.folder)
        }
    }

    // MARK: Verschicken

    /// Schickt Text und (falls da) Foto per iMessage an `recipient` (eigene Nummer oder Apple-ID).
    /// Fehler werden nur geloggt – die Anwesenheit läuft davon unabhängig weiter.
    nonisolated static func send(text: String, photo: URL?, to recipient: String) async -> Bool {
        let handle = normalizedHandle(recipient)
        guard !handle.isEmpty else { return false }
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        // POSIX file außerhalb des tell-Blocks – innerhalb deutet Nachrichten es nicht immer als Datei
        let file = photo.map { "set f to POSIX file \"\(esc($0.path))\"\n" } ?? ""
        let script = """
        \(file)tell application "Messages"
            set s to 1st account whose service type = iMessage
            set p to participant "\(esc(handle))" of s
            send "\(esc(text))" to p
            \(photo == nil ? "" : "send f to p")
        end tell
        """
        do {
            _ = try await MacScript.appleScript(script, timeout: 30)
            await SpotifyService.log("Anwesenheit: Foto per iMessage verschickt")
            return true
        } catch {
            await SpotifyService.log("Anwesenheit: iMessage mit Foto ging nicht raus – \(error.localizedDescription)")
            return false
        }
    }

    /// „+49 170 123-45 67“ → „+491701234567“, E-Mail bleibt (klein geschrieben).
    nonisolated static func normalizedHandle(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("@") { return t.lowercased() }
        let digits = t.filter { $0.isNumber }
        guard !digits.isEmpty else { return "" }
        if t.hasPrefix("+") { return "+" + digits }
        if digits.hasPrefix("00") { return "+" + digits.dropFirst(2) }
        return digits
    }

    // MARK: Hilfen

    private nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Eigene Fotos im Ordner, neueste zuerst (der Zeitstempel im Namen sortiert richtig).
    private nonisolated static func list(_ dir: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private nonisolated static func prune(_ dir: URL) {
        for url in list(dir).dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }
}
#endif
