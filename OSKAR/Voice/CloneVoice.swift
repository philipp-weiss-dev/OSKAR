import AVFoundation
import Foundation

/// Eigene Stimmen: Referenzaufnahmen (10–30 s), aus denen der lokale Stimm-Server (Chatterbox über mlx-audio) klont.
/// Gespeichert unter Application Support/OSKAR/Voices – nichts verlässt den Mac.
struct CloneVoice: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// Wann bestätigt wurde, dass die Stimme verwendet werden darf (eigene Stimme oder Einverständnis).
    var consentAt: Date

    static let prefix = "clone:"
    var tag: String { Self.prefix + id }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("OSKAR/Voices", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    var file: URL { Self.folder.appendingPathComponent(id + ".wav") }
    private static var index: URL { folder.appendingPathComponent("voices.json") }

    static func all() -> [CloneVoice] {
        guard let data = try? Data(contentsOf: index), let list = try? JSONDecoder().decode([CloneVoice].self, from: data) else { return [] }
        return list.filter { FileManager.default.fileExists(atPath: $0.file.path) }
    }
    private static func save(_ list: [CloneVoice]) {
        try? JSONEncoder().encode(list).write(to: index, options: .atomic)
    }
    static func voice(for tag: String) -> CloneVoice? {
        guard tag.hasPrefix(prefix) else { return nil }
        let id = String(tag.dropFirst(prefix.count))
        return all().first { $0.id == id }
    }

    /// Aufnahme oder Datei (WAV, M4A, MP3, AIFF …) übernehmen: Mono, 24 kHz, 16 Bit, höchstens 30 s, Stille vorn/hinten weg.
    static func add(name: String, from source: URL) throws -> CloneVoice {
        let v = CloneVoice(id: UUID().uuidString, name: name.isEmpty ? "Eigene Stimme" : name, consentAt: Date())
        try normalize(source, to: v.file)
        save(all() + [v])
        return v
    }

    static func remove(_ v: CloneVoice) {
        try? FileManager.default.removeItem(at: v.file)
        save(all().filter { $0.id != v.id })
    }

    struct AudioError: LocalizedError {
        let errorDescription: String?
    }

    static func normalize(_ source: URL, to target: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let input = try AVAudioFile(forReading: source)
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: input.processingFormat, to: mono) else {
            throw AudioError(errorDescription: "Dieses Audioformat kann ich nicht lesen.")
        }
        let frames = AVAudioFrameCount(min(input.length, AVAudioFramePosition(input.processingFormat.sampleRate * 60)))
        guard let src = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: max(frames, 1)) else { throw AudioError(errorDescription: "Kein Speicher.") }
        try input.read(into: src, frameCount: frames)
        let outCap = AVAudioFrameCount(Double(frames) * 24_000 / input.processingFormat.sampleRate) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: outCap) else { throw AudioError(errorDescription: "Kein Speicher.") }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return src
        }
        if let err { throw err }
        // Stille an den Rändern abschneiden, auf 30 s begrenzen
        let n = Int(out.frameLength)
        let s = out.floatChannelData![0]
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(s[i])) }
        guard peak > 0.01 else { throw AudioError(errorDescription: "Die Aufnahme ist (fast) stumm.") }
        let gate = peak * 0.05
        var a = 0, b = n - 1
        while a < n, abs(s[a]) < gate { a += 1 }
        while b > a, abs(s[b]) < gate { b -= 1 }
        a = max(0, a - 2400); b = min(n - 1, b + 4800)
        let length = min(b - a + 1, 30 * 24_000)
        guard length >= 3 * 24_000 else { throw AudioError(errorDescription: "Zu kurz – bitte mindestens 5, besser 10–30 Sekunden.") }
        let gain = min(0.9 / peak, 4)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        try? FileManager.default.removeItem(at: target)
        let file = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let clip = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(length)) else { return }
        clip.frameLength = AVAudioFrameCount(length)
        for i in 0..<length { clip.floatChannelData![0][i] = s[a + i] * gain }
        try file.write(from: clip)
    }

    /// Text zum Vorlesen für die Aufnahme – abwechslungsreich, mit Frage und Ausruf, damit der Klang lebendig wird.
    static let readingText = """
    Hallo, ich bin's. Heute probiere ich aus, wie meine Stimme klingt, wenn OSKAR mit ihr spricht. \
    Weißt du eigentlich, wie spät es ist? Ach, schon fast Mittag – dann koche ich uns gleich etwas Schönes! \
    Erst die Zwiebeln schneiden, dann langsam anbraten, und zum Schluss eine Prise Salz. Ganz ruhig, wir haben Zeit.
    """
}

#if os(macOS)
/// Startet den lokalen Stimm-Server (Python aus ~/OSKARVoice/.venv) und erzeugt damit Sätze in der geklonten Stimme.
/// Der Server stirbt mit OSKAR (EOF auf stdin, wie bei Haru) und lauscht nur auf 127.0.0.1 mit Zufalls-Token.
@MainActor
@Observable
final class CloneVoiceServer {
    static let shared = CloneVoiceServer()

    enum Phase: Equatable { case stopped, starting, ready, failed(String) }
    private(set) var phase: Phase = .stopped
    private(set) var lastMs: Int?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var lifeline: FileHandle?
    @ObservationIgnored private var port: Int?
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let token = UUID().uuidString

    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("OSKARVoice") }
    static var python: URL { folder.appendingPathComponent(".venv/bin/python") }
    /// mlx-audio ist installiert (Tools/voice/setup.sh).
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    var phaseText: String {
        switch phase {
        case .stopped: "Aus"
        case .starting: "Startet …"
        case .ready: "Bereit" + (lastMs.map { " – letzter Satz in \(String(format: "%.1f", Double($0) / 1000)) s" } ?? "")
        case .failed(let m): "Fehler: \(m)"
        }
    }

    /// Server starten, falls eine eigene Stimme gewählt ist (beim App-Start und bei der Stimmwahl).
    func prepareIfSelected() {
        if CloneVoice.voice(for: Prefs.voiceID) != nil { start() } else { stop() }
    }

    func start() {
        guard Self.isInstalled, process == nil else { return }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("oskar_voice_server.py")
        try? Self.script.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-u", script.path]
        var env = ProcessInfo.processInfo.environment
        env["OSKAR_VOICE_TOKEN"] = token
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        if let v = CloneVoice.voice(for: Prefs.voiceID) { env["OSKAR_VOICE_WARM"] = v.file.path }
        // Modell liegt im Cache – kein Netz nötig
        if FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub/models--mlx-community--chatterbox-8bit").path) {
            env["HF_HUB_OFFLINE"] = "1"
        }
        p.environment = env
        let stdin = Pipe()
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        p.standardInput = stdin
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingest(data, from: p) } }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(proc) } }
        }
        do { try p.run() } catch {
            phase = .failed(error.localizedDescription); return
        }
        process = p
        lifeline = stdin.fileHandleForWriting
        phase = .starting
        SpotifyService.log("Stimm-Server: startet (\(Self.python.path))")
    }

    func stop() {
        guard let p = process else { return }
        process = nil; port = nil
        try? lifeline?.close(); lifeline = nil
        p.terminate()
        phase = .stopped
        resolve()
    }

    private func ingest(_ data: Data, from p: Process) {
        guard p === process else { return }
        pending += String(decoding: data, as: UTF8.self)
        while let cut = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(pending[..<cut]).trimmingCharacters(in: .whitespaces)
            pending = String(pending[pending.index(after: cut)...])
            guard !line.isEmpty, !line.contains("%|") else { continue }
            SpotifyService.log("Stimm-Server: \(line)")
            if let r = line.range(of: #"ready on port (\d+)"#, options: .regularExpression) {
                port = Int(line[r].filter(\.isNumber))
                phase = .ready
                resolve()
            }
        }
    }

    private func exited(_ proc: Process) {
        guard proc === process else { return }
        process = nil; port = nil
        try? lifeline?.close(); lifeline = nil
        phase = .failed("Server beendet (Code \(proc.terminationStatus))")
        resolve()
    }

    private func resolve() {
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
    }

    /// Satz in der Stimme erzeugen. nil, wenn der Server (noch) nicht bereit ist – dann spricht die normale Stimme.
    func synthesize(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String) async -> AVAudioPCMBuffer? {
        if process == nil { start() }
        guard phase == .ready, let port else { return nil }
        guard let url = URL(string: "http://127.0.0.1:\(port)/speak") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["text": text, "ref": voice.file.path, "lang": String(language.prefix(2)),
                                   "exaggeration": Self.exaggeration(emotion), "cfg": 0.5]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let t0 = Date()
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        lastMs = Int(Date().timeIntervalSince(t0) * 1000)
        return Self.decodeWAV(data)
    }

    #if DEBUG
    /// OSKAR_VOICE_TEST=<Audiodatei>: Aufnahme normalisieren, Server starten, Sätze erzeugen und abspielen (ohne die Stimmliste zu ändern).
    static func selfTest(ref: String) {
        Task { @MainActor in
            let v = CloneVoice(id: "selftest", name: "Test", consentAt: Date())
            do { try CloneVoice.normalize(URL(fileURLWithPath: ref), to: v.file) } catch { print("[OSKAR.Voice] normalize:", error); return }
            print("[OSKAR.Voice] Referenz normalisiert:", (try? AVAudioFile(forReading: v.file).length).map { "\(Double($0) / 24000) s" } ?? "?")
            let server = CloneVoiceServer.shared
            server.start()
            for _ in 0..<240 where server.phase == .starting { try? await Task.sleep(for: .milliseconds(500)) }
            print("[OSKAR.Voice] Server:", server.phaseText)
            for (t, e) in [("Gleich da.", Emotion.neutral), ("Oh, das ist ja wunderbar geworden!", .begeistert), ("Lass dir ruhig Zeit, wir haben es nicht eilig.", .ruhe)] {
                let t0 = Date()
                let buf = await server.synthesize(t, voice: v, emotion: e, language: "de-DE")
                print("[OSKAR.Voice] \(e.rawValue): \(String(format: "%.2f", Date().timeIntervalSince(t0))) s → \(buf.map { String(format: "%.2f s Audio", Double($0.frameLength) / $0.format.sampleRate) } ?? "nil")")
                if let buf, let out = SpeechOutput.convert(buf) { _ = out }
            }
            try? FileManager.default.removeItem(at: v.file)
            server.stop()
            print("[OSKAR.Voice] fertig")
        }
    }
    #endif

    /// Ausdrucksstärke je Stimmung (Chatterbox: 0 = flach, 1 = sehr lebhaft).
    static func exaggeration(_ e: Emotion?) -> Double {
        switch e ?? .neutral {
        case .neutral: 0.45
        case .freude: 0.6
        case .begeistert: 0.75
        case .ruhe: 0.3
        case .zuneigung: 0.5
        case .neugierig: 0.55
        case .ueberrascht: 0.7
        case .besorgt: 0.45
        case .traurig: 0.35
        }
    }

    /// 16-Bit-PCM-WAV (wie Pythons wave-Modul es schreibt) → Float-Puffer.
    nonisolated static func decodeWAV(_ data: Data) -> AVAudioPCMBuffer? {
        guard data.count > 44, data.prefix(4) == Data("RIFF".utf8) else { return nil }
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 | Int(bytes[o+2]) << 16 | Int(bytes[o+3]) << 24 }
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 }
        var o = 12, rate = 24_000, channels = 1
        while o + 8 <= bytes.count {
            let id = String(decoding: bytes[o..<o+4], as: UTF8.self), size = u32(o + 4)
            if id == "fmt " { channels = u16(o + 10); rate = u32(o + 12) }
            if id == "data" {
                let start = o + 8, end = min(bytes.count, start + size)
                let frames = (end - start) / 2 / max(channels, 1)
                guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false),
                      let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(max(frames, 1))) else { return nil }
                buf.frameLength = AVAudioFrameCount(frames)
                let dst = buf.floatChannelData![0]
                for i in 0..<frames {
                    let v = Int16(bitPattern: UInt16(u16(start + i * 2 * channels)))
                    dst[i] = Float(v) / 32768
                }
                return buf
            }
            o += 8 + size + (size & 1)
        }
        return nil
    }

    nonisolated static let script = #"""
"""OSKARs lokaler Stimm-Server: klont eine Stimme aus einer Referenzaufnahme (Chatterbox über mlx-audio).

Läuft nur auf 127.0.0.1, verlangt das Token aus OSKAR_VOICE_TOKEN und beendet sich, sobald OSKAR weg ist
(EOF auf stdin oder neuer Elternprozess). Gibt beim Start "[voice] ready on port N" aus.

POST /speak  {"text": "...", "ref": "/pfad/stimme.wav", "lang": "de", "exaggeration": 0.5, "cfg": 0.5}
             → audio/wav (16 Bit, Mono, Abtastrate des Modells)
"""
import io, json, os, stat, sys, threading, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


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
    if stat.S_ISFIFO(os.fstat(0).st_mode):
        threading.Thread(target=_eof, daemon=True).start()
except OSError:
    pass
threading.Thread(target=_parent, args=(os.getppid(),), daemon=True).start()

MODEL = os.environ.get("OSKAR_VOICE_MODEL", "mlx-community/chatterbox-8bit")
TOKEN = os.environ.get("OSKAR_VOICE_TOKEN", "")

print(f"[voice] loading {MODEL}", flush=True)
import mlx.core as mx  # noqa: E402
import numpy as np  # noqa: E402
from mlx_audio.tts.utils import load_model  # noqa: E402

model = load_model(MODEL)
RATE = model.sample_rate
lock = threading.Lock()
conds_cache = {}


def conditionals(ref, exaggeration):
    key = (ref, os.path.getmtime(ref))
    c = conds_cache.get(key)
    if c is None:
        c = model.prepare_conditionals(ref, RATE, exaggeration)
        conds_cache.clear()  # nur die zuletzt genutzte Stimme warm halten
        conds_cache[key] = c
    return c


def synth(text, ref, lang, exaggeration, cfg):
    with lock:
        conds = conditionals(ref, exaggeration) if ref else None
        parts = [r.audio for r in model.generate(text, conds=conds, exaggeration=exaggeration, cfg_weight=cfg,
                                                 lang_code=lang, verbose=False)]
        audio = np.array(mx.concatenate(parts) if len(parts) > 1 else parts[0], dtype=np.float32)
        mx.clear_cache()
    pcm = (np.clip(audio, -1, 1) * 32767).astype(np.int16)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(pcm.tobytes())
    return buf.getvalue()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _reply(self, code, body, kind="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.headers.get("X-Token") != TOKEN:
            return self._reply(403, b"{}")
        self._reply(200, json.dumps({"model": MODEL, "rate": RATE}).encode())

    def do_POST(self):
        if self.headers.get("X-Token") != TOKEN or self.path != "/speak":
            return self._reply(403, b"{}")
        try:
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            t0 = time.time()
            wav = synth(req["text"], req.get("ref") or None, req.get("lang", "de"),
                        float(req.get("exaggeration", 0.5)), float(req.get("cfg", 0.5)))
            print(f"[voice] {len(req['text'])} Zeichen in {time.time() - t0:.2f} s", flush=True)
            self._reply(200, wav, "audio/wav")
        except Exception as e:  # Fehler an OSKAR melden, Server bleibt stehen
            print(f"[voice] error: {e}", flush=True)
            self._reply(500, json.dumps({"error": str(e)}).encode())


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
# Aufwärmen, damit der erste echte Satz nicht die Kompilierung bezahlt
try:
    synth("Hallo.", os.environ.get("OSKAR_VOICE_WARM") or None, "de", 0.5, 0.5)
except Exception as e:
    print(f"[voice] warmup: {e}", flush=True)
print(f"[voice] ready on port {server.server_address[1]}", flush=True)
server.serve_forever()
"""#
}
#endif
