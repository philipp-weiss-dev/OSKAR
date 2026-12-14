#if os(macOS)
import Darwin
import Foundation

/// Fehler rund um Haru – mit deutscher Meldung für Chat und Einstellungen.
struct HaruError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Nachrichtentypen des Haru-Servers (`python -m haru_mlx.native`, siehe haru_mlx/native.py).
enum HaruMessage: UInt8 {
    case audio = 0x01, start = 0x02, prepare = 0x03
    /// OSKAR-Patch (Tools/haru/inject.patch): Text, den Haru als Nächstes in eigener Stimme sagt.
    case inject = 0x04
    case hello = 0x10, frame = 0x11, text = 0x12, assets = 0x13, error = 0x14, ready = 0x15
}

/// Verbindung zum lokalen Haru-Server über einen Unix-Socket.
///
/// Rahmen: 1 Byte Typ, u32 Länge (little endian), dann die Nutzlast. Gelesen wird auf einem eigenen Thread,
/// geschrieben über eine serielle Queue – so blockiert der Mikrofon-Tap nie am Socket.
final class HaruClient: @unchecked Sendable {
    enum Event {
        case assets([String: Any])
        case hello(sampleRate: Int, frameSamples: Int, stepMs: Double)
        case frame(index: Int, stepMs: Double, pcm: [Float])
        case text(String)
        case error(String)
        case ready(seq: Int, ok: Bool, message: String?)
        case closed
    }

    private let fd: Int32
    private let writeQueue = DispatchQueue(label: "oskar.haru.write", qos: .userInteractive)
    private let lock = NSLock()
    private var isClosed = false
    /// Schutz vor kaputten Rahmen (ein Frame hat ~25 KB, ASSETS einige KB).
    private static let maxPayload = 64 << 20

    init(path: String) throws {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw HaruError("Socket ließ sich nicht anlegen (\(String(cString: strerror(errno))))") }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(s)
            throw HaruError("Socket-Pfad zu lang: \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let status = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            let e = errno
            Darwin.close(s)
            throw HaruError("Keine Verbindung zum Haru-Server (\(String(cString: strerror(e)))).")
        }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        fd = s
    }

    deinit { Darwin.close(fd) }

    /// Liest Nachrichten auf einem eigenen Thread, bis die Verbindung zu ist. `handler` läuft auf diesem Thread.
    func startReading(_ handler: @escaping (Event) -> Void) {
        let thread = Thread { [self] in
            while let (kind, payload) = readMessage() {
                if let event = Self.decode(kind, payload) { handler(event) }
            }
            handler(.closed)
        }
        thread.name = "oskar.haru.read"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Weckt den Lese-Thread mit EOF; der Deskriptor selbst wird erst in deinit geschlossen.
    func close() {
        lock.lock()
        let was = isClosed
        isClosed = true
        lock.unlock()
        if !was { shutdown(fd, SHUT_RDWR) }
    }

    private var closed: Bool { lock.lock(); defer { lock.unlock() }; return isClosed }

    // MARK: Senden

    /// Float32-PCM, mono, 48 kHz – beliebige Länge.
    func sendAudio(_ samples: [Float]) {
        guard !samples.isEmpty, !closed else { return }
        writeQueue.async { [self] in
            samples.withUnsafeBytes { send(.audio, $0) }
        }
    }

    func sendJSON(_ kind: HaruMessage, _ object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        writeQueue.async { [self] in
            data.withUnsafeBytes { send(kind, $0) }
        }
    }

    /// Nur auf `writeQueue`.
    private func send(_ kind: HaruMessage, _ bytes: UnsafeRawBufferPointer) {
        guard !closed else { return }
        var header = [UInt8](repeating: 0, count: 5)
        header[0] = kind.rawValue
        let length = UInt32(bytes.count)
        for i in 0..<4 { header[1 + i] = UInt8((length >> (8 * UInt32(i))) & 0xff) }
        let ok = header.withUnsafeBytes { writeAll($0) } && writeAll(bytes)
        if !ok { close() }
    }

    private func writeAll(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.baseAddress else { return true }
        var offset = 0
        while offset < bytes.count {
            let n = write(fd, base + offset, bytes.count - offset)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            offset += n
        }
        return true
    }

    // MARK: Lesen

    private func readExactly(_ count: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, count - got) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            got += n
        }
        return data
    }

    /// Nächste Nachricht oder nil, wenn die Verbindung geschlossen ist (oder ein Timeout greift).
    func readMessage() -> (UInt8, [UInt8])? {
        guard let header = readExactly(5) else { return nil }
        let length = header[1...4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard length <= Self.maxPayload else { return nil }
        if length == 0 { return (header[0], []) }
        guard let payload = readExactly(length) else { return nil }
        return (header[0], payload)
    }

    static func decode(_ kind: UInt8, _ payload: [UInt8]) -> Event? {
        switch HaruMessage(rawValue: kind) {
        case .assets:
            return .assets(json(payload))
        case .hello:
            let j = json(payload)
            return .hello(sampleRate: (j["sample_rate"] as? NSNumber)?.intValue ?? 48_000,
                          frameSamples: (j["frame_samples"] as? NSNumber)?.intValue ?? 6400,
                          stepMs: (j["step_ms"] as? NSNumber)?.doubleValue ?? 0)
        case .frame:
            guard payload.count >= 8 else { return nil }
            return payload.withUnsafeBytes { raw in
                let index = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)))
                let step = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
                let count = (payload.count - 8) / 4
                var pcm = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    pcm[i] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8 + 4 * i, as: UInt32.self)))
                }
                return .frame(index: index, stepMs: Double(step), pcm: pcm)
            }
        case .text:
            return .text(String(decoding: payload, as: UTF8.self))
        case .error:
            return .error(json(payload)["message"] as? String ?? "Unbekannter Fehler des Haru-Servers")
        case .ready:
            let j = json(payload)
            return .ready(seq: (j["seq"] as? NSNumber)?.intValue ?? 0, ok: j["ok"] as? Bool ?? false, message: j["message"] as? String)
        default:
            return nil
        }
    }

    static func json(_ payload: [UInt8]) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(payload))) as? [String: Any] ?? [:]
    }

    /// Kurz verbinden, ASSETS lesen, wieder trennen (für „Server testen“). Der Server schickt ASSETS sofort.
    static func probeAssets(path: String, timeout: Int = 10) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let client = try HaruClient(path: path)
                    var tv = timeval(tv_sec: timeout, tv_usec: 0)
                    setsockopt(client.fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    defer { client.close() }
                    guard let (kind, payload) = client.readMessage() else {
                        throw HaruError("Der Haru-Server hat nicht geantwortet (läuft gerade ein Gespräch?).")
                    }
                    guard kind == HaruMessage.assets.rawValue else {
                        throw HaruError("Unerwartete Antwort des Haru-Servers (Typ \(kind)).")
                    }
                    cont.resume(returning: json(payload))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}
#endif
