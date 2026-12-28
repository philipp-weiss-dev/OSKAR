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
        return hits.count == 1 ? hits[0] : nil
    }
    private static func plain(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
    }
}
