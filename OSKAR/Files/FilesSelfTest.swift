#if DEBUG && os(macOS)
import Foundation

/// Selbsttest (nur Debug): `OSKAR_FILES_TEST=<Ordner>` erstellt jede Dateiart im Ordner und liest sie wieder.
/// `OSKAR_FILES_READ` (Pfade, mit | getrennt) liest vorhandene Dateien, `OSKAR_FILES_WEB` (Adressen, mit |) über den internen Browser,
/// `OSKAR_FILES_MEDIA=<Ordner mit Fotos und Videos>` prüft Schnitt, Terminal und Pfadangaben, `OSKAR_FILES_ASK` stellt danach eine echte Frage ans Modell.
@MainActor
enum FilesSelfTest {
    static let sample = #"""
    # Musterlösung Analysis

    Kostet **$5 oder $6**, *kursiv*, `code_x`, [Link](https://www.kit.edu) & <Sonderzeichen>.

    ## Aufgabe 1 (Grenzwert)

    1. Es gilt $\lim_{n\to\infty} \left(1+\frac{1}{n}\right)^n = e$.
       - Unterpunkt mit $x_1^2 + \sqrt[3]{y}$
       - noch einer
    2. Umformen:

       $$\int_0^1 \frac{x^2}{\sqrt{1+x}}\,dx = \sum_{k=0}^{\infty} \binom{n}{k} a_k$$

    3. Fertig.

    \begin{align} f(x) &= (x+1)^2 \\ &= x^2 + 2x + 1 \end{align}

    $$A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}, \quad |x| = \begin{cases} x & \text{falls } x \ge 0 \\ -x & \text{sonst} \end{cases}$$

    ## Aufgabe 2 (Tabelle)

    | Größe | Wert | Anteil |
    |:--|--:|:-:|
    | Mittelwert $\bar{x}$ | 12,5 | 25 % |
    | Summe | =SUM(B2:B2) | 0721 |

    ```python
    def f(x):
        return x**2 < 3
    ```

    ```svg
    <svg xmlns="http://www.w3.org/2000/svg" width="300" height="90"><rect width="120" height="60" x="10" y="10" fill="#2f6fde"/><text x="150" y="45" font-size="18">Skizze</text></svg>
    ```
    """#

    static var folder: URL? { ProcessInfo.processInfo.environment["OSKAR_FILES_TEST"].map { URL(fileURLWithPath: $0, isDirectory: true) } }

    static func run(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let folder else { return }
        func list(_ k: String) -> [String] { (env[k] ?? "").split(separator: "|").map(String.init) }
        func show(_ s: String, _ n: Int = 700) -> String { String(s.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(n)) }
        Task { @MainActor in
            setbuf(stdout, nil)
            if env["OSKAR_FILES_MAKE"] != nil {
                for ext in ["pdf", "docx", "xlsx", "pptx", "png", "rtf", "html", "csv", "md"] {
                    let url = folder.appendingPathComponent("probe.\(ext)")
                    do {
                        try await FileMaker.render(sample, ext: ext, title: "Probe").write(to: url)
                        let c = try await FileReader.read(url)
                        let ok = c.text.contains("Mittelwert") || c.text.contains("Aufgabe 1")
                        print("[DATEI] \(ok ? "ok    " : "FALSCH") \(ext) \(c.kind) | \(show(c.text, 900))")
                    } catch { print("[DATEI] FEHLER \(ext): \(error.localizedDescription)") }
                }
                for (path, want) in [("/etc", false), ("~/Library/LaunchAgents", false), ("~/.ssh", false), ("~/Documents", true), ("~", true), ("~/Documents/../.ssh", false)] {
                    let got = FileMaker.allowed(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
                    print("[DATEI] \(got == want ? "ok    " : "FALSCH") Ort \(path)")
                }
                let j = JSON.arguments(#"{"name":"a.pdf","content":"\(x\) und \\frac{1}{2} \"z\"\n\sum \alpha"}"#)
                print("[DATEI] \(j["content"]?.string == "\\(x\\) und \\frac{1}{2} \"z\"\n\\sum \\alpha" ? "ok    " : "FALSCH") JSON \(j.prettyString)")
                let rescued = MathNode.parse("\u{0C}rac{1}{2} \t" + "imes x").plain
                print("[DATEI] \(rescued == "1/2 × x" ? "ok    " : "FALSCH") Rettung \(rescued)")
            }
            if let clips = env["OSKAR_FILES_MEDIA"] { await MediaSelfTest.run(clips: clips, folder: folder) }
            for p in list("OSKAR_FILES_READ") {
                let t = Date()
                do {
                    let c = try await FileReader.read(URL(fileURLWithPath: p))
                    print("[LESEN] \((p as NSString).lastPathComponent) \(String(format: "%.1f s", -t.timeIntervalSinceNow)) \(c.kind) \(c.text.count) Zeichen | \(c.note) | \(show(c.text, 350))")
                } catch { print("[LESEN] FEHLER \((p as NSString).lastPathComponent): \(error.localizedDescription)") }
            }
            for u in list("OSKAR_FILES_WEB") {
                let first = await OskarBrowser.shared.run(action: "open", url: u, query: nil, target: nil, text: nil, submit: false)
                let again = await OskarBrowser.shared.run(action: "read", url: nil, query: nil, target: nil, text: nil, submit: false)
                print("[WEB] \(u) → \(show(first, 420))\n      erneut: \(again.count) Zeichen, \(show(again, 160))")
            }
            // „Aktion;Adresse;target;query“, mit | getrennt
            for c in list("OSKAR_FILES_BROWSE") {
                let p = c.split(separator: ";", omittingEmptySubsequences: false).map(String.init) + ["", "", ""], t = Date()
                let r = await OskarBrowser.shared.run(action: p[0], url: p[1].isEmpty ? nil : p[1], query: p[3].isEmpty ? nil : p[3], target: p[2].isEmpty ? nil : p[2], text: nil, submit: false)
                print("[SEITE] \(c) (\(String(format: "%.1f s", -t.timeIntervalSinceNow)), \(r.count) Zeichen)\n\(r.prefix(3500))\n")
            }
            if let p = env["OSKAR_FILES_PAGE"], let html = try? String(contentsOfFile: p, encoding: .utf8) {
                for n in ["seite.pdf", "seite.png"] {
                    do { print("[SATZ] \(try await FileMaker.run(["name": .string(n), "content": .string(html)]))") } catch { print("[SATZ] FEHLER \(error.localizedDescription)") }
                }
            }
            if let q = env["OSKAR_FILES_ASK"] {
                let old = ToolBox.onEvent
                ToolBox.onEvent = { e in
                    old?(e)
                    switch e {
                    case .started(_, let n, let i): print("[FRAGE] → \(n) \(show(i.prettyString, 260))")
                    case .finished(_, let o): print("[FRAGE]   ← \(o.isError ? "FEHLER " : "")\(show(o.content.string ?? "", 220))")
                    }
                }
                let t = Date()
                let said = await model.send(q, speak: false)
                print("[FRAGE] Antwort nach \(Int(-t.timeIntervalSinceNow)) s: \(said ?? "nil")")
            }
            exit(0)
        }
    }
}
#endif
