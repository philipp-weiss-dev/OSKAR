import Foundation
import Observation

/// Etwas, das OSKAR selbst gebaut hat: ein Bild zum Anfassen oder eine Mini-App, die sich Dinge merkt.
struct Creation: Codable, Identifiable, Equatable {
    enum Size: String, Codable, CaseIterable {
        case klein, normal, gross
        var bigger: Size { self == .klein ? .normal : .gross }
        var smaller: Size { self == .gross ? .normal : .klein }
    }
    struct Version: Codable, Equatable {
        var code: String
        /// Der Wunsch, aus dem diese Fassung entstand.
        var wish: String
        var date = Date()
    }

    var id = UUID()
    var title: String
    var symbol: String
    var size: Size
    /// Eigener Farbton (`CreationPalette.tones`), nil = Farbe der Persona.
    var tone: String?
    /// Aufbau, den das Modell gewählt hat – damit das nächste Werk anders aussieht.
    var layout: String?
    /// Älteste zuerst.
    var versions: [Version]
    /// Welche Fassung gerade gilt – beim Zurücknehmen bleiben die neueren stehen, bis wieder etwas geändert wird.
    var at = 0
    var opened = Date()

    var code: String { versions[at].code }
    var canUndo: Bool { at > 0 }
    var canRedo: Bool { at < versions.count - 1 }

    static let keep = 20
    mutating func add(_ v: Version) {
        versions = Array((versions.prefix(at + 1) + [v]).suffix(Self.keep))
        at = versions.count - 1
    }
}

/// Alle Werke auf diesem Gerät: je eine Datei für den Bauplan und eine für die Daten darin.
@MainActor
@Observable
final class CreationStore {
    #if DEBUG && os(macOS)
    static let shared = CreationStore(directory: CreationSelfTest.folder?.appending(path: "Werke"))
    #else
    static let shared = CreationStore()
    #endif
    /// Zuletzt geöffnete zuerst.
    private(set) var all: [Creation] = []
    @ObservationIgnored private let dir: URL

    init(directory: URL? = nil) {
        dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "OSKAR/Werke", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        all = files.filter { $0.lastPathComponent.hasSuffix(".werk.json") }
            .compactMap { try? JSONDecoder().decode(Creation.self, from: Data(contentsOf: $0)) }
            .filter { $0.versions.indices.contains($0.at) }
            .sorted { $0.opened > $1.opened }
    }

    private func file(_ id: UUID) -> URL { dir.appending(path: id.uuidString + ".werk.json") }
    private func dataFile(_ id: UUID) -> URL { dir.appending(path: id.uuidString + ".daten.json") }

    func save(_ c: Creation) throws {
        try JSONEncoder().encode(c).write(to: file(c.id), options: .atomic)
        all.removeAll { $0.id == c.id }
        all.append(c)
        all.sort { $0.opened > $1.opened }
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: dataFile(id))
        all.removeAll { $0.id == id }
    }

    /// Was der Nutzer im Werk eingegeben hat, als JSON-Text.
    func data(_ id: UUID) -> String? {
        guard let s = try? String(contentsOf: dataFile(id), encoding: .utf8), (try? JSON.parse(Data(s.utf8))) != nil else { return nil }
        return s
    }
    /// Kommt aus dem Werk selbst, gilt also als fremd: nur gültiges JSON in begrenzter Größe.
    func setData(_ id: UUID, _ text: String) {
        let d = Data(text.utf8)
        guard d.count <= 4_000_000, (try? JSON.parse(d)) != nil else { return }
        try? d.write(to: dataFile(id), options: .atomic)
    }

    /// Werk zum genannten Namen; ohne eindeutigen Treffer nil.
    func named(_ name: String) -> Creation? {
        let n = Self.plain(name)
        guard !n.isEmpty else { return nil }
        if let c = all.first(where: { Self.plain($0.title) == n }) { return c }
        let hits = all.filter { let t = Self.plain($0.title); return t.contains(n) || (t.count >= 4 && n.contains(t)) }
        if !hits.isEmpty { return hits.count == 1 ? hits[0] : nil }
        let near = related(to: name)
        return near.count == 1 ? near[0] : nil
    }

    /// Werke, die dem Thema nach passen: gleicher Wortanfang („Atemübung“ ↔ „Atemrad“) oder gleiches Grundwort („Quiz“ ↔ „Musikquiz“) im Titel, sonst im Wunsch, aus dem sie entstanden.
    func related(to text: String) -> [Creation] {
        let common: Set = ["eine", "einen", "einer", "mein", "meine", "meinen", "bitte", "neue", "neuen", "musik", "music", "lied", "song", "spotify", "playlist", "werk", "timer", "wecker", "starten", "beginnen"]
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map { Self.plain(String($0)) }.filter { $0.count >= 4 && !common.contains($0) } }
        let asked = words(text)
        guard !asked.isEmpty else { return [] }
        func share(_ a: String, _ b: String, _ n: Int) -> Bool { a.commonPrefix(with: b).count >= min(n, a.count, b.count) }
        let byTitle = all.filter { c in words(c.title).contains { t in asked.contains { share($0, t, 4) || t.hasSuffix($0) || $0.hasSuffix(t) } } }
        if !byTitle.isEmpty { return byTitle }
        return all.filter { c in
            let nouns = (c.versions.first?.wish ?? "").split(separator: " ").filter { $0.first?.isUppercase == true }.joined(separator: " ")
            return words(nouns).contains { t in asked.contains { $0.count >= 5 && t.count >= 5 && share($0, t, 5) } }
        }
    }
    private static func plain(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
    }
}
