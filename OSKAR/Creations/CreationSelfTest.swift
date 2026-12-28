#if DEBUG && os(macOS)
import AppKit
import WebKit

/// Selbsttest (nur Debug): `OSKAR_CREATION_TEST=<Ordner>` baut die Wünsche aus `OSKAR_CREATION_WISHES` (mit | getrennt; „+“ davor = Änderung am offenen Werk, „>“ = normaler Satz an OSKAR)
/// mit dem echten Modell und legt Code und Bilder im Ordner ab. Gespeichert wird dort statt bei den Werken des Nutzers.
@MainActor
enum CreationSelfTest {
    static var folder: URL? { ProcessInfo.processInfo.environment["OSKAR_CREATION_TEST"].map { URL(fileURLWithPath: $0, isDirectory: true) } }

    static func run(_ model: AppModel) {
        guard let folder else { return }
        let wishes = (ProcessInfo.processInfo.environment["OSKAR_CREATION_WISHES"] ?? "").split(separator: "|").map(String.init)
        Task { @MainActor in
            setbuf(stdout, nil)
            try? await Task.sleep(for: .seconds(3))
            let stage = CreationStage.shared
            for (n, wish) in wishes.enumerated() {
                let start = Date(), change = wish.hasPrefix("+")
                var first = 0.0
                let watch = Task { @MainActor in
                    var i = 0
                    while !Task.isCancelled {
                        if first == 0, stage.clarity > 0.1 { first = -start.timeIntervalSinceNow }
                        if i % 8 == 7 { snap(folder.appending(path: "\(n)-\(String(format: "%02d", i / 8)).jpg")) }
                        i += 1
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                if wish.hasPrefix(">") {
                    let said = await model.send(String(wish.dropFirst()), speak: false)
                    watch.cancel()
                    try? await Task.sleep(for: .seconds(2.5))
                    snap(folder.appending(path: "\(n)-fertig.jpg"))
                    print("[OSKAR.Werk] \(n) \(wish) → \(said ?? "nil") | \(String(format: "%.0f s", -start.timeIntervalSinceNow)) | \(stage.phase) \(stage.size) | \(stage.current?.title ?? "–") | Fassungen \(stage.current?.versions.count ?? 0) | offen: \(stage.problem ?? "nichts")")
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                let r = await stage.build(change ? String(wish.dropFirst()) : wish, change: change ? stage.current : nil)
                watch.cancel()
                print("[OSKAR.Werk] \(n) \(r.ok ? "OK" : "NEIN") \(String(format: "erstes Bild %.0f s, fertig %.0f s", first, -start.timeIntervalSinceNow)) | \(stage.current?.title ?? "–") | \(r.text) | offen: \(stage.problem ?? "nichts")")
                try? stage.current?.code.write(to: folder.appending(path: "\(n).html"), atomically: true, encoding: .utf8)
                try? await Task.sleep(for: .seconds(2.5))
                snap(folder.appending(path: "\(n)-fertig.jpg"))
            }
            exit(0)
        }
    }

    private static func snap(_ url: URL) {
        guard let v = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) else { return }
        // Eigenes Fenster über screencapture – Web-Inhalt und Metal fehlen in cacheDisplay
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-tjpg", "-l\(v.windowNumber)", url.path]
        try? p.run()
    }
}
#endif
