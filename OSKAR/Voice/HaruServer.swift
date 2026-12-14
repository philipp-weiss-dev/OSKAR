#if os(macOS)
import AppKit
import Foundation

/// Startet und verwaltet den Python-Server von Haru (`python -m haru_mlx.native`).
///
/// Der Server lädt das Modell einmal (~10 GB, das dauert) und bleibt zwischen Gesprächen warm.
/// Nach `Prefs.haruIdleMinutes` ohne Gespräch und beim Beenden von OSKAR wird er gestoppt.
@MainActor
@Observable
final class HaruServer {
    static let shared = HaruServer()

    enum Phase: Equatable {
        case stopped
        case starting(String)
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .stopped
    /// Vom Server gemessene Schrittzeit pro 133-ms-Frame.
    private(set) var stepMs: Double?
    /// Letzte Zeilen der Server-Ausgabe (für Fehlermeldungen und die Einstellungen).
    private(set) var logTail: [String] = []

    private struct Config: Equatable { let language: String; let int8: Bool; let path: String }

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var launched: Config?
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Error>] = []
    @ObservationIgnored private var users = 0
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var stopping = false
    /// Schreib-Ende der stdin-Pipe des Servers. OSKAR schreibt nie hinein – stirbt OSKAR (auch per SIGKILL oder Absturz),
    /// schließt der Kernel es, der Server sieht EOF und beendet sich (siehe `watchdog`).
    @ObservationIgnored private var lifeline: FileHandle?

    /// Eigener Socket – kollidiert nicht mit einer separat laufenden Haru.app (die nutzt haru.sock).
    nonisolated static var socketPath: String { (NSTemporaryDirectory() as NSString).appendingPathComponent("oskar-haru.sock") }

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HaruServer.shared.terminateNow() }
        }
    }

    var isReady: Bool { phase == .ready && process?.isRunning == true }
    /// Läuft oder startet gerade (beobachtbar, für die Einstellungen).
    var isUp: Bool {
        switch phase {
        case .ready, .starting: true
        default: false
        }
    }

    var phaseText: String {
        switch phase {
        case .stopped: "Aus"
        case .starting(let s): s
        case .ready: "Bereit" + (stepMs.map { " – \(Int($0)) ms pro Schritt" } ?? "")
        case .failed(let m): "Fehler: \(m)"
        }
    }

    // MARK: Installation

    struct Install {
        let folder: URL
        let python: URL
        let package: URL
        let venv: Bool
        let hasPackage: Bool
        /// Lokal vorhandener Checkpoint (Hugging-Face-Cache), sonst nil = Download beim ersten Start.
        let checkpoint: URL?
        var ready: Bool { venv && hasPackage }
    }

    static func install(at path: String = Prefs.haruPath) -> Install {
        let folder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let package = folder.appendingPathComponent("haru_mlx")
        let python = package.appendingPathComponent(".venv/bin/python")
        let fm = FileManager.default
        return Install(folder: folder, python: python, package: package,
                       venv: fm.isExecutableFile(atPath: python.path),
                       hasPackage: fm.fileExists(atPath: package.appendingPathComponent("haru_mlx/native.py").path),
                       checkpoint: checkpoint())
    }

    /// Sucht higurashi-ai/Haru-4B im Hugging-Face-Cache (HF_HUB_CACHE, HF_HOME/hub oder ~/.cache/huggingface/hub).
    static func checkpoint() -> URL? {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hub = env["HF_HUB_CACHE"].map { URL(fileURLWithPath: $0) }
            ?? env["HF_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("hub") }
            ?? home.appendingPathComponent(".cache/huggingface/hub")
        let snapshots = hub.appendingPathComponent("models--higurashi-ai--Haru-4B/snapshots")
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let complete = dirs.filter { dir in
            guard fm.fileExists(atPath: dir.appendingPathComponent("config.json").path),
                  fm.fileExists(atPath: dir.appendingPathComponent("tokenizer.json").path),
                  let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
            let weights = files.filter { $0.hasSuffix(".safetensors") }
            guard !weights.isEmpty else { return false }
            // Geteilter Checkpoint: alle Teile müssen da sein (Dateinamen model-0000X-of-0000N)
            if let any = weights.first(where: { $0.contains("-of-") }),
               let n = Int(any.split(separator: "-").last?.split(separator: ".").first ?? "") {
                return weights.filter { $0.contains("-of-") }.count >= n
            }
            return true
        }
        return complete.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
    }

    // MARK: Nutzung

    /// Ein Gespräch beginnt – Leerlauf-Abschaltung aussetzen.
    func beginUse() {
        users += 1
        idleTask?.cancel(); idleTask = nil
    }

    /// Gespräch vorbei – nach der Leerlaufzeit wird der Server beendet.
    func endUse() {
        users = max(0, users - 1)
        if users == 0 { scheduleIdle() }
    }

    /// Nur für einen fertig geladenen Server: Während Download und Laden (bis zu 45 min) darf der Leerlauf ihn nicht
    /// abschießen – sonst beginnt das nächste Gespräch wieder von vorn. Den Start begrenzt `timeoutTask`;
    /// sobald „ready“ kommt, wird der Leerlauf (bei `users == 0`) dort scharf gestellt.
    private func scheduleIdle() {
        idleTask?.cancel(); idleTask = nil
        guard process != nil, phase == .ready else { return }
        let minutes = Prefs.haruIdleMinutes
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Double(minutes) * 60))
            guard let self, !Task.isCancelled, self.users == 0, self.process != nil, self.phase == .ready else { return }
            SpotifyService.log("Haru: \(minutes) min ohne Gespräch – Server wird beendet.")
            self.stop()
        }
    }

    /// Startet den Server bei Bedarf und wartet, bis er „ready“ meldet. Läuft er schon mit denselben
    /// Einstellungen, kehrt das sofort zurück; geänderte Einstellungen (Sprache, int8, Ordner) starten ihn neu.
    func ensureRunning(language: String) async throws {
        let want = Config(language: language, int8: Prefs.haruInt8, path: Prefs.haruPath)
        if let p = process, p.isRunning, launched == want {
            switch phase {
            case .ready: return
            case .starting: try await waitReady(); return
            default: break
            }
        }
        if process != nil { stop() }
        try launch(want)
        try await waitReady()
    }

    private func waitReady() async throws {
        switch phase {
        case .ready: return
        case .failed(let m): throw HaruError(m)
        case .stopped: throw HaruError("Haru-Server wurde gestoppt.")
        case .starting: break
        }
        try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    private func resolve(_ error: Error?) {
        let w = waiters
        waiters = []
        for c in w {
            if let error { c.resume(throwing: error) } else { c.resume() }
        }
    }

    private func launch(_ cfg: Config) throws {
        let inst = Self.install(at: cfg.path)
        guard inst.venv else {
            phase = .failed("Python-Umgebung fehlt")
            throw HaruError("Haru ist nicht eingerichtet: \(inst.python.path) fehlt. Siehe Tools/haru/setup.sh.")
        }
        guard inst.hasPackage else {
            phase = .failed("haru_mlx fehlt")
            throw HaruError("Im Haru-Ordner fehlt haru_mlx/haru_mlx/native.py – stimmt der Ordner (\(inst.folder.path))?")
        }
        Self.killOrphans(onlyOrphaned: false)
        let p = Process()
        p.executableURL = inst.python
        p.currentDirectoryURL = inst.package
        // Statt `-m haru_mlx.native` über den Wächter starten – der Server stirbt so mit OSKAR
        var args = ["-c", Self.watchdog, "--socket", Self.socketPath, "--language", cfg.language,
                    "--quantize", cfg.int8 ? "8" : "none"]
        // Liegt der Checkpoint schon im Cache, direkt angeben – dann braucht der Start kein Netz.
        if let ckpt = inst.checkpoint { args += ["--model", ckpt.path] }
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        // Aus dem Finder gestartet fehlt Homebrew im PATH – ffmpeg braucht Haru für MP3/M4A-Stimmproben
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        p.environment = env
        // Lebensader: Lese-Ende als stdin des Servers, Schreib-Ende bleibt nur bei OSKAR (close-on-exec, damit
        // andere Kindprozesse es nicht erben und die Pipe nach OSKARs Tod offen halten)
        let stdin = Pipe()
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        p.standardInput = stdin
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingest(data, from: p) } }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(proc) } }
        }
        pending = ""
        logTail = []
        stepMs = nil
        stopping = false
        do {
            try p.run()
        } catch {
            try? stdin.fileHandleForWriting.close()
            phase = .failed(error.localizedDescription)
            throw HaruError("Haru-Server ließ sich nicht starten: \(error.localizedDescription)")
        }
        try? lifeline?.close()
        lifeline = stdin.fileHandleForWriting
        process = p
        launched = cfg
        phase = .starting(inst.checkpoint == nil ? "Haru lädt das Modell herunter (~10 GB) …" : "Haru lädt das Modell …")
        SpotifyService.log("Haru: \(inst.python.path) -m haru_mlx.native (mit Wächter) \(args.dropFirst(2).joined(separator: " "))")
        // Erster Start mit Download kann sehr lange dauern, danach reichen ein paar Minuten
        let limit: Double = inst.checkpoint == nil ? 45 * 60 : 6 * 60
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard let self, !Task.isCancelled, self.process === p, case .starting = self.phase else { return }
            let tail = self.lastLines(3)
            SpotifyService.log("Haru: Start nach \(Int(limit / 60)) min abgebrochen.")
            // Erst die Wartenden mit dem eigentlichen Grund bedienen – stop() würde sie sonst mit „gestoppt“ abspeisen
            self.resolve(HaruError("Haru-Server ist nach \(Int(limit / 60)) Minuten nicht bereit." + (tail.isEmpty ? "" : "\n" + tail)))
            self.stop()
            // Bleibt auch nach dem Prozessende stehen (exited() überschreibt .failed nicht)
            self.phase = .failed("Zeitüberschreitung beim Start")
        }
    }

    // MARK: Ausgabe des Servers

    private func ingest(_ data: Data, from p: Process) {
        guard p === process else { return }
        pending += String(decoding: data, as: UTF8.self)
        // tqdm-Fortschritt kommt mit \r, normale Zeilen mit \n
        while let cut = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(pending[..<cut]).trimmingCharacters(in: .whitespaces)
            pending = String(pending[pending.index(after: cut)...])
            if !line.isEmpty { handle(line) }
        }
    }

    private func handle(_ line: String) {
        let progress = line.contains("%|")
        if progress, let last = logTail.last, last.contains("%|") { logTail.removeLast() }
        logTail.append(line)
        if logTail.count > 80 { logTail.removeFirst(logTail.count - 80) }
        if !progress { SpotifyService.log("Haru-Server: \(line)") }

        if line.contains("[native] ready on") {
            if let r = line.range(of: #"step (\d+) ms"#, options: .regularExpression) {
                stepMs = Double(line[r].filter(\.isNumber))
            }
            timeoutTask?.cancel()
            phase = .ready
            resolve(nil)
            if users == 0 { scheduleIdle() }
            return
        }
        guard case .starting = phase else { return }
        if progress, let r = line.range(of: #"\d+%"#, options: .regularExpression) {
            let pct = line[r].dropLast()
            let download = line.contains("safetensors") || line.contains("Fetching") || line.contains("Download") || line.contains("B/s")
            phase = .starting(download ? "Haru lädt das Modell herunter … \(pct) %" : "Haru startet … \(pct) %")
        } else if line.localizedCaseInsensitiveContains("loading") {
            phase = .starting("Haru lädt das Modell in den Speicher …")
        } else if line.localizedCaseInsensitiveContains("quantiz") {
            phase = .starting("Haru verkleinert das Modell (8 Bit) …")
        }
    }

    private func lastLines(_ n: Int) -> String {
        logTail.filter { !$0.contains("%|") }.suffix(n).joined(separator: "\n")
    }

    private func exited(_ proc: Process) {
        guard proc === process else { return }
        let code = proc.terminationStatus
        let intentional = stopping
        process = nil
        launched = nil
        try? lifeline?.close(); lifeline = nil
        timeoutTask?.cancel()
        idleTask?.cancel()
        try? FileManager.default.removeItem(atPath: Self.socketPath)
        if intentional {
            // Ein Fehler (z. B. Zeitüberschreitung beim Start, der selbst stop() ruft) bleibt sichtbar
            if case .failed = phase {} else { phase = .stopped }
            resolve(HaruError("Haru-Server wurde gestoppt."))
        } else {
            let tail = lastLines(4)
            let message = "Haru-Server beendet (Code \(code))" + (tail.isEmpty ? "" : ": " + tail)
            SpotifyService.log("Haru: " + message)
            phase = .failed(message)
            resolve(HaruError(message))
        }
    }

    // MARK: Stoppen

    func stop() {
        idleTask?.cancel(); idleTask = nil
        timeoutTask?.cancel(); timeoutTask = nil
        guard let p = process else {
            if case .failed = phase {} else { phase = .stopped }
            return
        }
        stopping = true
        if p.isRunning {
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                if p.isRunning { kill(pid, SIGKILL) }
            }
        }
        phase = .stopped
        resolve(HaruError("Haru-Server wurde gestoppt."))
    }

    /// OSKAR wird beendet – Server sofort mitnehmen (blockiert höchstens ~1 s).
    private func terminateNow() {
        guard let p = process, p.isRunning else { return }
        stopping = true
        p.terminate()
        let deadline = Date().addingTimeInterval(1)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(atPath: Self.socketPath)
    }

    // MARK: Verwaiste Server

    /// Beim App-Start aufrufen: beendet Haru-Server eines früheren OSKAR-Laufs, der abgestürzt ist, zwangsbeendet oder
    /// aus Xcode gestoppt wurde (willTerminate lief dann nie) – sonst belegen sie bis zum nächsten Haru-Gespräch ~10 GB.
    /// Trifft nur echte Waisen (Elternprozess launchd), nie einen gerade von diesem OSKAR gestarteten Server.
    /// Kehrt sofort zurück, die Arbeit läuft im Hintergrund.
    nonisolated static func cleanUpOrphans() {
        DispatchQueue.global(qos: .utility).async { killOrphans(onlyOrphaned: true) }
    }

    /// Python-Wächter vor `haru_mlx.native`: Der Server beendet sich, sobald OSKAR weg ist – über EOF auf der
    /// stdin-Pipe (der Kernel schließt das Schreib-Ende, wie auch immer OSKAR stirbt) und zur Sicherheit über
    /// einen Wechsel des Elternprozesses (Waise → launchd). Danach läuft das Modul wie mit `python -m`.
    /// Die letzte Zeile muss `haru_mlx.native` enthalten – darauf sucht `killOrphans` (vor „--socket …“).
    nonisolated private static let watchdog = #"""
    import os, stat, sys, threading, time, runpy
    def _eof():
        try:
            while os.read(0, 4096):
                pass
        except OSError:
            return
        os._exit(0)
    def _parent(start):
        while os.getppid() == start:
            time.sleep(2)
        os._exit(0)
    try:
        _pipe = stat.S_ISFIFO(os.fstat(0).st_mode)
    except OSError:
        _pipe = False
    if _pipe:
        threading.Thread(target=_eof, name="oskar-eof", daemon=True).start()
    threading.Thread(target=_parent, args=(os.getppid(),), name="oskar-parent", daemon=True).start()
    sys.argv[0] = "haru_mlx.native"; runpy.run_module("haru_mlx.native", run_name="__main__", alter_sys=True)
    """#

    /// Haru-Server an unserem Socket beenden. `onlyOrphaned`: nur die ohne lebenden Elternprozess (Start-Aufräumen);
    /// sonst alle (vor einem Neustart – der Socket wird ohnehin neu gebunden). Blockiert kurz, nicht auf dem Hauptthread
    /// mit `onlyOrphaned` aufrufen.
    nonisolated private static func killOrphans(onlyOrphaned: Bool) {
        // Unabhängig davon, ob die Socket-Datei noch existiert (z. B. nach Aufräumen des Temp-Ordners).
        // Passt auf den Wächter-Start (`-c … haru_mlx.native") --socket …`) wie auf alte `-m haru_mlx.native --socket …`.
        let pattern = "haru_mlx\\.native.*--socket " + posixEscaped(socketPath)
        let me = getpid()
        let pids = matchingPIDs(pattern).filter { pid in
            pid != me && (!onlyOrphaned || parentPID(of: pid) == 1)
        }
        if !pids.isEmpty {
            for pid in pids { kill(pid, SIGTERM) }
            // Kurz warten, dann hart – ein hängender Server soll nicht weiter Speicher halten
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline, pids.contains(where: { kill($0, 0) == 0 }) { usleep(50_000) }
            for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            let list = pids.map(String.init).joined(separator: ", ")
            Task { @MainActor in SpotifyService.log("Haru: alten Server-Prozess beendet (PID \(list)).") }
        }
        // Beim Start-Aufräumen den Socket nur anfassen, wenn wirklich eine Waise dran hing – ein eigener Server
        // dieses Laufs könnte ihn schon gebunden haben
        if !onlyOrphaned || !pids.isEmpty { try? FileManager.default.removeItem(atPath: socketPath) }
    }

    nonisolated private static func matchingPIDs(_ pattern: String) -> [pid_t] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", pattern]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    }

    nonisolated private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Für pgrep (POSIX-ERE): nur echte Sonderzeichen maskieren.
    nonisolated private static func posixEscaped(_ s: String) -> String {
        var r = ""
        for ch in s {
            if "\\^$.|?*+()[]{}".contains(ch) { r.append("\\") }
            r.append(ch)
        }
        return r
    }

    // MARK: Test

    /// Für die Einstellungen: Server starten, verbinden, Sprachen zeigen – und wieder stoppen, falls er vorher aus war.
    func test(language: String) async -> String {
        let wasRunning = isReady
        defer { if !wasRunning && users == 0 { stop() } }
        do {
            try await ensureRunning(language: language)
            let assets = try await HaruClient.probeAssets(path: Self.socketPath)
            let langs = (assets["languages"] as? [[String: Any]] ?? []).compactMap { $0["code"] as? String }
            let precision = assets["precision"] as? String ?? "?"
            let step = (assets["step_ms"] as? NSNumber).map { "\(Int($0.doubleValue)) ms" } ?? "?"
            let voices = (assets["voices"] as? [String: Any])?.keys.sorted() ?? []
            return "Läuft: \(precision), \(step) pro Schritt (Echtzeit-Grenze 133 ms)\nSprachen: \(langs.joined(separator: ", "))"
                + "\nMitgelieferte Stimmen: \(voices.isEmpty ? "keine" : voices.joined(separator: ", "))"
        } catch {
            return "Fehler: \(error.localizedDescription)"
        }
    }
}
#endif
