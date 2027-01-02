#if os(macOS)
import Foundation

/// Startet Programme so, dass sie sich immer beenden lassen: eigene Prozessgruppe, Ausgabe in Dateien statt Pipes.
/// Mit Pipes wartet das Lesen auf jeden Enkelprozess, der die Pipe noch offen hält – ein „Zeitlimit“ griff dann erst viel später.
enum Subprocess {
    struct Result: Sendable { let status: Int32; let out: String; let err: String; let timedOut: Bool }

    static func run(_ exe: String, _ args: [String], folder: URL? = nil, environment: [String: String]? = nil, timeout: Double) async throws -> Result {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = ["out", "err"].map { dir.appendingPathComponent($0) }
        let handles = try files.map { url in
            FileManager.default.createFile(atPath: url.path, contents: nil)
            return try FileHandle(forWritingTo: url)
        }
        defer { handles.forEach { try? $0.close() } }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let folder { p.currentDirectoryURL = folder }
        if let environment { p.environment = environment }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = handles[0]
        p.standardError = handles[1]

        let box = Box(p)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                p.terminationHandler = { _ in cont.resume() }
                do { try p.run() } catch { p.terminationHandler = nil; cont.resume(throwing: error); return }
                box.started()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { box.stop(timedOut: true) }
            }
        } onCancel: { box.stop(timedOut: false) }
        try Task.checkCancellation()
        return Result(status: p.terminationStatus, out: read(files[0]), err: read(files[1]), timedOut: box.timedOut)
    }

    /// Höchstens 2 MB – ein Befehl kann beliebig viel ausgeben.
    private static func read(_ url: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        return String(decoding: (try? h.read(upToCount: 2_000_000)) ?? Data(), as: UTF8.self)
    }

    private final class Box: @unchecked Sendable {
        private let process: Process, lock = NSLock()
        private var running = false, stopped = false, late = false
        init(_ p: Process) { process = p }
        var timedOut: Bool { lock.withLock { late } }

        func started() {
            let stopNow = lock.withLock { running = true; return stopped }
            if stopNow { end() } // schon vor dem Start abgebrochen
        }
        func stop(timedOut: Bool) {
            let act = lock.withLock { () -> Bool in
                guard !stopped, !running || process.isRunning else { return false }
                stopped = true
                if running { late = timedOut }
                return running
            }
            if act { end() }
        }
        private func end() {
            let pid = process.processIdentifier
            guard pid > 0, process.isRunning else { return }
            // Foundation gibt jedem Prozess eine eigene Gruppe – so enden auch die Programme, die er selbst gestartet hat
            let group = getpgid(pid) == pid
            kill(group ? -pid : pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
                if process.isRunning { kill(group ? -pid : pid, SIGKILL) }
            }
        }
    }
}

/// Werkzeug `mac_shell`: Terminal-Befehle direkt in zsh. Ersetzt `do shell script` in AppleScript, wo doppelte Anführungszeichen,
/// fehlende Homebrew-Pfade und verschluckte Zeilenumbrüche fast jeden längeren Befehl scheitern ließen.
enum MacShell {
    static let description = "Führt einen Terminal-Befehl (zsh) aus und liefert Ausgabe und Fehler. Für alles, wofür es kein eigenes Werkzeug gibt: Dateien verschieben, umbenennen, packen, "
        + "Bilder umwandeln (sips), Ton umwandeln (afconvert), PDF und Text verarbeiten, Git, Python, Homebrew-Programme. Schreib den Befehl genau wie im Terminal; Variablen, Pipes und mehrere Zeilen gehen. "
        + "Nicht über AppleScript „do shell script“. Fotos holen: photos. Videos schneiden: video – dafür kein ffmpeg suchen. Nur Programme des Systems und aus Homebrew, nie welche aus fremden Projektordnern. "
        + "Dateien und Ordner löschen: trash (legt in den Papierkorb), nie rm, außer der Nutzer will es endgültig. "
        + "Nichts installieren, ohne dass der Nutzer es will. Verändernde Befehle bestätigt der Nutzer automatisch."

    static func run(_ command: String, folder: String?, timeout: Double?) async throws -> String {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { throw err("command fehlt.") }
        let limit = min(max(timeout ?? 120, 5), 1800)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["LANG"] = env["LANG"] ?? "de_DE.UTF-8"
        env["PAGER"] = "cat"; env["GIT_PAGER"] = "cat"; env["GIT_TERMINAL_PROMPT"] = "0"
        let r = try await Subprocess.run("/bin/zsh", ["-c", command], folder: try MacFiles.root(folder), environment: env, timeout: limit)
        let out = clip(r.out), problem = clip(r.err)
        let text = [out, problem].filter { !$0.isEmpty }.joined(separator: "\n")
        if r.timedOut { throw err("Nach \(Int(limit)) s abgebrochen. Dauert es länger, gib timeout an (höchstens 1800).\(text.isEmpty ? "" : " Bis dahin:\n\(text)")") }
        guard r.status == 0 else {
            // grep & Co. melden „nichts gefunden“ mit 1 und ohne Text – das ist kein Fehler
            if r.status == 1, problem.isEmpty { return out.isEmpty ? "Kein Treffer, keine Ausgabe (Exit 1)." : out }
            throw err("Exit \(r.status): \(text.isEmpty ? "ohne Meldung" : text)" + hint(problem))
        }
        return text.isEmpty ? "OK (keine Ausgabe)" : text
    }

    /// Der Finder übersetzt Ordnernamen nur: „~/Schreibtisch“ heißt auf der Platte „~/Desktop“. Ohne das legt mkdir einen zweiten Ordner an.
    /// Gibt es wirklich einen eigenen Ordner mit dem deutschen Namen (und Inhalt), bleibt der Befehl, wie er ist.
    static func realFolders(_ command: String, home: String = NSHomeDirectory()) -> String {
        var out = command
        for (german, real) in [("Schreibtisch", "Desktop"), ("Dokumente", "Documents"), ("Bilder", "Pictures"), ("Musik", "Music"), ("Filme", "Movies")] {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: home + "/" + german)) ?? []
            guard !files.contains(where: { !$0.hasPrefix(".") }) else { continue }
            let start = #"(~|\$HOME|\$\{HOME\}|"# + NSRegularExpression.escapedPattern(for: home) + ")/"
            out = out.replacingOccurrences(of: start + german + #"(?=[/\s"';&|)]|$)"#, with: "$1/" + real, options: .regularExpression)
        }
        return out
    }

    private static func hint(_ problem: String) -> String {
        guard let r = problem.range(of: #"command not found: \S+"#, options: .regularExpression) else { return "" }
        let tool = problem[r].split(separator: " ").last.map(String.init) ?? ""
        if tool.hasPrefix("ff") { return "\n\(tool) ist nicht installiert und nicht nötig: Videos schneidet das Werkzeug video." }
        return "\n\(tool) ist nicht installiert. Nicht in fremden Ordnern danach suchen: nimm ein Bordmittel oder ein anderes Werkzeug, sonst sag dem Nutzer, was fehlt."
    }

    static func clip(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 12_000 ? "\(t.prefix(8_000))\n… (gekürzt) …\n\(t.suffix(3_500))" : t
    }

    // MARK: Rückfrage

    /// Liest der Befehl nur nach? Erlaubt sind wenige Programme, die nichts schreiben und keine Dateiinhalte zeigen.
    /// Alles Unbekannte gilt als verändernd – dann wird gefragt.
    static func onlyLooks(_ command: String) -> Bool {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, c.range(of: #"[`<>\\\n\r(){}=!#]|\$|\*\*|(?<!&)&(?!&)|\|\|?&"#, options: .regularExpression) == nil else { return false }
        // Trennzeichen in Anführungszeichen machen die Aufteilung unzuverlässig → fragen
        if c.range(of: #"(["'])[^"']*[|;&][^"']*\1"#, options: .regularExpression) != nil { return false }
        let chains = c.replacingOccurrences(of: "&&", with: ";").replacingOccurrences(of: "||", with: ";").split(separator: ";", omittingEmptySubsequences: false)
        return chains.allSatisfy { chain in
            let parts = chain.split(separator: "|", omittingEmptySubsequences: false).map { words(String($0)) }
            return !parts.isEmpty && parts.enumerated().allSatisfy { $0.offset == 0 ? source($0.element) : filter($0.element) }
        }
    }

    private static func words(_ s: String) -> [String] { s.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func source(_ w: [String]) -> Bool {
        guard let name = w.first else { return false }
        let args = w.dropFirst()
        switch name {
        case "ls", "pwd", "du", "df", "stat", "mdls", "mdfind", "which", "whoami", "uptime", "sw_vers", "uname", "echo", "system_profiler", "cal": return true
        case "date": return args.allSatisfy { $0.hasPrefix("+") || $0.hasPrefix("'+") || $0.hasPrefix("\"+") }
        case "sips": return args.contains { $0 == "-g" || $0 == "--getProperty" }
            && !args.contains { $0.hasPrefix("-") && !["-g", "--getProperty", "-1", "--oneLine"].contains($0) }
        case "pmset": return args.first == "-g"
        case "find": return !args.contains { a in ["-exec", "-ok", "-delete", "-fprint", "-fls"].contains { a.contains($0) } }
        default: return false
        }
    }

    /// Hinter einer Pipe: nur, was den Datenstrom kürzt – ohne Dateinamen, sonst läse es eine beliebige Datei.
    private static func filter(_ w: [String]) -> Bool {
        guard let name = w.first else { return false }
        let args = w.dropFirst()
        let plain = args.filter { !$0.hasPrefix("-") }
        switch name {
        case "head", "tail": return args.allSatisfy { $0.range(of: #"^-?[nc]?\d*$"#, options: .regularExpression) != nil }
        case "wc": return args.allSatisfy { $0.range(of: #"^-[lwcm]+$"#, options: .regularExpression) != nil }
        case "sort": return args.allSatisfy { $0.range(of: #"^-[rnuhf]+$"#, options: .regularExpression) != nil }
        case "uniq": return args.allSatisfy { $0.range(of: #"^-[cdu]+$"#, options: .regularExpression) != nil }
        case "grep": return plain.count == 1 && args.allSatisfy { !$0.hasPrefix("-") || $0.range(of: #"^-[ivEFcwno]+$"#, options: .regularExpression) != nil }
        default: return false
        }
    }

    private static func err(_ m: String) -> NSError { NSError(domain: "OSKAR.MacShell", code: 1, userInfo: [NSLocalizedDescriptionKey: m]) }
}
#endif
