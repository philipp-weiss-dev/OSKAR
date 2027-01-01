#if DEBUG && os(macOS)
import AppKit
import WebKit

/// Selbsttest (nur Debug): `OSKAR_CREATION_TEST=<Ordner>` baut die Wünsche aus `OSKAR_CREATION_WISHES` (mit | getrennt; „+“ davor = Änderung am offenen Werk, „>“ = normaler Satz an OSKAR,
/// „=Datei“ = fertige Antwort statt des Modells („=~Datei“ = langsam geschrieben), „!Code“ = JavaScript im offenen Werk ausführen, „!“ allein = schließen, „#800x600“ = Fenstergröße)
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
                        if wish.hasPrefix("=~") || i % 8 == 7 { snap(folder.appending(path: "\(n)-\(String(format: "%02d", wish.hasPrefix("=~") ? i : i / 8)).jpg")) }
                        i += 1
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                if wish.hasPrefix("?") {
                    // Messen: welche Ebene ist wie groß? „?+“ stupst die Ansicht danach einmal an
                    watch.cancel()
                    if let w = stage.web {
                        let js = try? await w.callAsyncJavaScript("return JSON.stringify({h:innerHeight,w:innerWidth,doc:document.documentElement.scrollHeight,body:document.body.getBoundingClientRect().height,y:scrollY,klasse:document.documentElement.className,sicht:document.visibilityState,deckkraft:[...document.body.children].filter(e=>!/SCRIPT|STYLE/.test(e.tagName)).map(e=>getComputedStyle(e).opacity)})", contentWorld: .page) as? String
                        print("[OSKAR.Mass] \(n) Fenster zu sehen: \(w.window?.occlusionState.contains(.visible) ?? false) | klar \(stage.clarity) | Fläche \(stage.contentFrame) | Ansicht \(w.frame) | sichtbar \(w.visibleRect) | Platz \(w.superview?.frame ?? .zero) | Seite \(js ?? "–")")
                        func walk(_ l: CALayer, _ d: Int) { if d < 9 { print("[OSKAR.Mass] \(String(repeating: " ", count: d))\(type(of: l)) \(l.name ?? "") \(l.frame) \(l.masksToBounds ? "schneidet" : "")"); l.sublayers?.forEach { walk($0, d + 1) } } }
                        if let l = w.layer { walk(l, 0) }
                        if wish == "?+" { let f = w.frame; w.frame.size.height -= 1; try? await Task.sleep(for: .milliseconds(120)); w.frame = f }
                    }
                    try? await Task.sleep(for: .milliseconds(900))
                    snap(folder.appending(path: "\(n)-mass.jpg"))
                    print("[OSKAR.Werk] \(n) \(wish)")
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                if wish.hasPrefix("!") || wish.hasPrefix("#") {
                    watch.cancel()
                    if wish.hasPrefix("#") {
                        let v = wish.dropFirst().split(separator: "x").compactMap { Double($0) }
                        if v.count == 2, let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) { w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - v[1], width: v[0], height: v[1]), display: true, animate: false) }
                    } else if wish == "!" { stage.close() } else { _ = try? await stage.web?.callAsyncJavaScript(String(wish.dropFirst()), contentWorld: .page) }
                    for (k, wait) in [150, 350, 900, 1500].enumerated() {
                        try? await Task.sleep(for: .milliseconds(wait))
                        snap(folder.appending(path: "\(n)-nach\(k).jpg"))
                    }
                    print("[OSKAR.Werk] \(n) \(wish.prefix(60)) | Platz \(SwarmSignal.shared.seat.map { "\($0.integral)" } ?? "–") | Form \(SwarmSignal.shared.workForm.map { "\($0.kind) \($0.value)" } ?? "–") | wartet oben: \(stage.perched)")
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                let real = stage.ask
                if wish.hasPrefix("=~"), let text = try? String(contentsOfFile: String(wish.dropFirst(2)), encoding: .utf8) {
                    // Wie das Modell: erst überlegen, dann Stück für Stück schreiben
                    stage.ask = { _, _, show in
                        try await Task.sleep(for: .seconds(9))
                        for k in 1...24 { show(String(text.prefix(text.count * k / 24))); try await Task.sleep(for: .milliseconds(420)) }
                        return text
                    }
                } else if wish.hasPrefix("="), let text = try? String(contentsOfFile: String(wish.dropFirst()), encoding: .utf8) { stage.ask = { _, _, show in show(text); try await Task.sleep(for: .seconds(1.6)); return text } }
                defer { stage.ask = real }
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
                for (k, wait) in [100, 400, 700].enumerated() {
                    try? await Task.sleep(for: .milliseconds(wait))
                    snap(folder.appending(path: "\(n)-da\(k).jpg"))
                }
                try? await Task.sleep(for: .seconds(1.6))
                snap(folder.appending(path: "\(n)-fertig.jpg"))
                try? await Task.sleep(for: .milliseconds(300))
            }
            exit(0)
        }
    }

    private static func snap(_ url: URL) {
        guard let v = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) else { return }
        // Bei gesperrtem Bildschirm gibt es keine Fensterbilder: Seite und Schwarm einzeln zeichnen und übereinanderlegen
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true, let c = v.contentView {
            guard let rep = c.bitmapImageRepForCachingDisplay(in: c.bounds) else { return }
            c.cacheDisplay(in: c.bounds, to: rep)
            let stage = CreationStage.shared, frame = stage.contentFrame, clear = stage.clarity
            let save = { (page: NSImage?) in
                let out = NSImage(size: c.bounds.size)
                out.lockFocus()
                NSColor.black.setFill(); c.bounds.fill()
                page?.draw(in: NSRect(x: frame.minX, y: c.bounds.height - frame.maxY, width: frame.width, height: frame.height), from: .zero, operation: .sourceOver, fraction: clear)
                rep.draw(in: c.bounds, from: .zero, operation: .screen, fraction: 1, respectFlipped: true, hints: nil)
                out.unlockFocus()
                guard let t = out.tiffRepresentation, let b = NSBitmapImageRep(data: t) else { return }
                try? b.representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: url)
            }
            if let w = stage.web { w.takeSnapshot(with: nil) { i, _ in save(i) } } else { save(nil) }
            return
        }
        // Eigenes Fenster über screencapture – Web-Inhalt und Metal fehlen in cacheDisplay
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-tjpg", "-l\(v.windowNumber)", url.path]
        try? p.run()
    }
}
#endif
