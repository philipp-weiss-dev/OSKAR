#if os(macOS)
import CryptoKit
import Foundation

/// Zweites lokales Modell neben Apple Intelligence: laden, prüfen, auswählen, löschen. Läuft über MLX (`LocalBrain`).
@MainActor
@Observable
final class LocalModelStore {
    static let shared = LocalModelStore()

    enum Phase: Equatable { case missing, loading(Double), ready, failed(String) }
    private(set) var phase: Phase = LocalModelStore.isInstalled ? .ready : .missing
    @ObservationIgnored private var job: Task<Void, Never>?

    // MARK: - Das Modell

    nonisolated static let title = "Qwen3.5 4B"
    private struct File { let name: String; let bytes: Int64; let sha256: String? }
    /// Fester Stand: Was geladen wird, ist genau das, was mit OSKARs Werkzeugen getestet wurde.
    private nonisolated static let source = "https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit/resolve/32f3e8ecf65426fc3306969496342d504bfa13f3/"
    private nonisolated static let files = [
        File(name: "chat_template.jinja", bytes: 7_756, sha256: nil),
        File(name: "config.json", bytes: 3_366, sha256: nil),
        File(name: "model.safetensors.index.json", bytes: 101_944, sha256: nil),
        File(name: "preprocessor_config.json", bytes: 390, sha256: nil),
        File(name: "processor_config.json", bytes: 1_300, sha256: nil),
        File(name: "tokenizer_config.json", bytes: 1_139, sha256: nil),
        File(name: "tokenizer.json", bytes: 19_989_343, sha256: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
        File(name: "model.safetensors", bytes: 3_034_300_695, sha256: "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
    ]
    nonisolated static var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/Modelle/Qwen3.5-4B-MLX-4bit", isDirectory: true)
    }

    // MARK: - Zustand

    /// Kann dieser Mac das Modell ausführen (macOS 27, Apple-Chip, MLX eingebaut)?
    nonisolated static var isSupported: Bool {
        #if canImport(MLXFoundationModels) && arch(arm64)
        if #available(macOS 27.0, *) { return true }
        #endif
        return false
    }

    /// Alle Dateien in voller Größe da. Die Prüfsumme wurde beim Laden geprüft.
    nonisolated static var isInstalled: Bool {
        files.allSatisfy { size(folder.appendingPathComponent($0.name)) == $0.bytes }
    }

    /// Ordner des Modells, wenn es gewählt und nutzbar ist – sonst antwortet Apples Modell.
    nonisolated static var activeFolder: URL? {
        Prefs.localBrain == .qwen && isSupported && isInstalled ? folder : nil
    }

    private nonisolated static func size(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    // MARK: - Laden und Löschen

    func download() {
        guard job == nil else { return }
        phase = .loading(0)
        job = Task {
            do {
                try await fetchAll()
                phase = .ready
            } catch is CancellationError { phase = .missing } catch let e as URLError where e.code == .cancelled { phase = .missing } catch {
                phase = .failed(error.localizedDescription)
            }
            job = nil
        }
    }

    func cancel() { job?.cancel() }

    func delete() {
        if Prefs.localBrain == .qwen { Prefs.localBrain = .apple }
        LocalModelStore.unload()
        try? FileManager.default.removeItem(at: Self.folder)
        phase = .missing
    }

    /// Gibt den Speicher frei, wenn wieder Apples Modell antwortet.
    static func unload() {
        #if canImport(MLXFoundationModels)
        if #available(macOS 27.0, *) { MLXBrain.unload() }
        #endif
    }

    private struct LoadError: LocalizedError { let errorDescription: String? }

    private func fetchAll() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        // Platz für Modell plus 2 GB Luft
        if let free = try Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < Self.totalBytes + 2_000_000_000 {
            throw LoadError(errorDescription: "Zu wenig Speicherplatz: \(Self.totalBytes.formatted(.byteCount(style: .file))) plus 2 GB Reserve nötig.")
        }
        var done: Int64 = 0
        for file in Self.files {
            let target = Self.folder.appendingPathComponent(file.name)
            if Self.size(target) != file.bytes {
                guard let url = URL(string: Self.source + file.name) else { continue }
                let base = done
                let (temp, status) = try await Transfer { [weak self] got in
                    Task { @MainActor in
                        guard let self, case .loading = self.phase else { return }
                        self.phase = .loading(Double(base + got) / Double(Self.totalBytes))
                    }
                }.run(url)
                defer { try? fm.removeItem(at: temp) }
                guard status == 200, Self.size(temp) == file.bytes else {
                    throw LoadError(errorDescription: "\(file.name) kam nicht vollständig an. Bitte noch einmal laden.")
                }
                if let want = file.sha256 {
                    let got = try await Task.detached { try Self.sha256(temp) }.value
                    guard got == want else { throw LoadError(errorDescription: "\(file.name) ist beschädigt. Bitte noch einmal laden.") }
                }
                try Task.checkCancellation()
                try? fm.removeItem(at: target)
                try fm.moveItem(at: temp, to: target)
            }
            done += file.bytes
        }
    }

    private nonisolated static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 8 << 20), !block.isEmpty { hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Ein Download mit Fortschritt. Eigene Sitzung, weil `URLSession.download(from:delegate:)` keinen Fortschritt meldet (gemessen: 0 Aufrufe).
    private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let report: @Sendable (Int64) -> Void
        private var waiting: CheckedContinuation<(URL, Int), Error>?
        private var result: Result<(URL, Int), Error>?
        private var shown: Int64 = 0

        init(_ report: @escaping @Sendable (Int64) -> Void) { self.report = report }

        func run(_ url: URL) async throws -> (URL, Int) {
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let task = session.downloadTask(with: url)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting = $0; task.resume() }
            } onCancel: { task.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesWritten - shown > 10_000_000 else { return }
            shown = totalBytesWritten
            report(totalBytesWritten)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // Das System löscht die Datei gleich nach diesem Aufruf
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("OSKAR-\(UUID().uuidString)")
            result = Result {
                try FileManager.default.moveItem(at: location, to: kept)
                return (kept, (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            waiting?.resume(with: error.map { .failure($0) } ?? result ?? .failure(URLError(.unknown)))
            waiting = nil
        }
    }
}
#endif
