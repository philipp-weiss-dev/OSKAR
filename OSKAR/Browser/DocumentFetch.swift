import Foundation
import WebKit

/// Holt eine Datei über den internen Browser – mit dessen Anmeldung, z. B. ein PDF aus ILIAS. Sie liegt nur kurz im
/// temporären Ordner und wird nach dem Lesen gelöscht.
@MainActor
final class DocumentFetch: NSObject, WKDownloadDelegate {
    struct Failure: LocalizedError { let errorDescription: String? }
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-web-\(UUID().uuidString)")
    private var file: URL?, mime: String?
    private var outcome: Result<URL, Error>?
    private var waiting: CheckedContinuation<URL, Error>?
    private var download: WKDownload?

    func start(_ d: WKDownload) { download = d; d.delegate = self }
    /// Mit Rückruf statt `await`: Kommt der Empfänger erst einen Takt später dazu, bricht WebKit den Download manchmal ab („cancelled“).
    func start(_ web: WKWebView, _ request: URLRequest) { web.startDownload(using: request) { self.start($0) } }

    /// Wartet auf die Datei, liest sie und räumt auf.
    func read(timeout: Double = 90) async throws -> (name: String, content: FileReader.Content) {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await arrive(timeout)
        return (url.lastPathComponent, try await FileReader.read(url, mime: mime))
    }

    /// Wartet auf die Datei und liefert sie unverändert (zum Speichern).
    func take(timeout: Double = 60) async throws -> (Data, String) {
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try await arrive(timeout)
        return (try Data(contentsOf: url), url.lastPathComponent)
    }

    private func arrive(_ timeout: Double) async throws -> URL {
        let clock = Task { try await Task.sleep(for: .seconds(timeout)); self.stop("Die Datei wurde nicht rechtzeitig geladen.") }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                if let outcome { c.resume(with: outcome) } else { waiting = c }
            }
        } onCancel: { Task { @MainActor in self.stop("Abgebrochen.") } }
    }

    private func stop(_ why: String) { download?.cancel { _ in }; finish(.failure(Failure(errorDescription: why))) }
    private func finish(_ r: Result<URL, Error>) {
        guard outcome == nil else { return }
        outcome = r
        waiting?.resume(with: r); waiting = nil
    }

    func download(_ d: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard status < 400 else { completionHandler(nil); finish(.failure(Failure(errorDescription: "Der Server gibt die Datei nicht heraus (Fehler \(status))."))); return }
        guard response.expectedContentLength <= Int64(FileReader.maxBytes) else {
            completionHandler(nil); finish(.failure(Failure(errorDescription: "Die Datei ist zu groß zum Lesen."))); return
        }
        mime = response.mimeType
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (suggestedFilename as NSString).lastPathComponent
        let url = dir.appendingPathComponent(name.isEmpty || name.hasPrefix(".") ? "Dokument" : name)
        file = url
        completionHandler(url)
    }
    func downloadDidFinish(_ d: WKDownload) {
        finish(file.map { .success($0) } ?? .failure(Failure(errorDescription: "Die Datei kam nicht an.")))
    }
    func download(_ d: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        finish(.failure(Failure(errorDescription: "Die Datei ließ sich nicht laden (\(error.localizedDescription)).")))
    }
}
