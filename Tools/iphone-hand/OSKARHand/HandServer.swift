import Foundation

/// Kleiner Dienst für genau einen Mac: je Nachricht vier Byte Länge (Big Endian) und JSON.
final class HandServer: @unchecked Sendable {
    struct Job { let request: [String: Any]; let reply: ([String: Any]) -> Void }

    private let fd: Int32
    private let token: Data
    private let lock = NSCondition()
    private var jobs: [Job] = []
    private var contact = Date()
    private var done = false

    var lastContact: Date { lock.withLock { contact } }
    var stopped: Bool { lock.withLock { done } }

    /// `host` ist die Adresse des iPhones im verschlüsselten Entwickler-Tunnel; im offenen WLAN ist der Dienst nicht zu sehen.
    init(host: String, port: UInt16, token: String) throws {
        self.token = Data(token.utf8)
        var a = sockaddr_in6()
        a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); a.sin6_family = sa_family_t(AF_INET6); a.sin6_port = port.bigEndian
        // Nur eine private Tunnel-Adresse (fd00::/8), nie „alle Schnittstellen“
        guard inet_pton(AF_INET6, host, &a.sin6_addr) == 1, withUnsafeBytes(of: a.sin6_addr, { $0[0] == 0xfd }) else { throw POSIXError(.EINVAL) }
        fd = socket(AF_INET6, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        guard fd >= 0, ok == 0, listen(fd, 2) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRNOTAVAIL) }
    }

    func start() {
        Thread.detachNewThread { [self] in
            while !stopped {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { break }
                var yes: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
                // Eine Verbindung nach der anderen; wer sich nicht ausweist, hält sie höchstens fünf Sekunden auf
                serve(c)
                Darwin.close(c)
            }
        }
    }

    func close() { lock.withLock { done = true }; shutdown(fd, SHUT_RDWR); Darwin.close(fd) }

    func next(wait: TimeInterval) -> Job? {
        lock.lock(); defer { lock.unlock() }
        if jobs.isEmpty { lock.wait(until: Date().addingTimeInterval(wait)) }
        return jobs.isEmpty ? nil : jobs.removeFirst()
    }

    private func serve(_ c: Int32) {
        timeout(c, 5)
        guard let first = read(c), let t = first["token"] as? String, same(Data(t.utf8), token) else { return }
        guard write(c, ["ok": true]) else { return }
        timeout(c, 45)
        while !stopped, let r = read(c) {
            lock.withLock { contact = Date() }
            if r["do"] as? String == "ping" { guard write(c, ["ok": true]) else { return }; continue }
            if r["do"] as? String == "stop" { _ = write(c, ["ok": true]); lock.withLock { done = true }; return }
            let wait = DispatchSemaphore(value: 0)
            var answer: [String: Any] = [:]
            lock.lock(); jobs.append(Job(request: r) { answer = $0; wait.signal() }); lock.signal(); lock.unlock()
            wait.wait()
            lock.withLock { contact = Date() }
            guard write(c, answer) else { return }
        }
    }

    private func timeout(_ c: Int32, _ s: Int) {
        var t = timeval(tv_sec: s, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    private func same(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func bytes(_ c: Int32, _ n: Int) -> Data? {
        var d = Data(count: n), got = 0
        while got < n {
            let k = d.withUnsafeMutableBytes { recv(c, $0.baseAddress! + got, n - got, 0) }
            guard k > 0 else { return nil }
            got += k
        }
        return d
    }

    private func read(_ c: Int32) -> [String: Any]? {
        guard let h = bytes(c, 4) else { return nil }
        let n = h.reduce(0) { $0 << 8 | Int($1) }
        guard n > 0, n <= 65536, let d = bytes(c, n) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private func write(_ c: Int32, _ o: [String: Any]) -> Bool {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return false }
        var out = withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) }; out.append(d)
        var sent = 0
        while sent < out.count {
            let k = out.withUnsafeBytes { send(c, $0.baseAddress! + sent, out.count - sent, 0) }
            guard k > 0 else { return false }
            sent += k
        }
        return true
    }
}
