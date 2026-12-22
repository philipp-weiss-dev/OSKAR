import Foundation
import Network
import Security
import CryptoKit

// Transport: TLS mit vorab geteiltem Schlüssel (PSK) direkt im lokalen Netz, gefunden über Bonjour.
// Kein Server, keine Cloud. Es hört nur etwas zu, wenn `Handoff` das ausdrücklich startet.

enum LinkService {
    static let link = "_oskar-link._tcp"
    static let pair = "_oskar-pair._tcp"
}

enum LinkTLS {
    /// `loopback`: nur für Tests auf einem einzelnen Rechner.
    static func parameters(keys: [SymmetricKey], loopback: Bool = false) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let o = tls.securityProtocolOptions
        for k in keys {
            let t = LinkCrypto.tls(k)
            sec_protocol_options_add_pre_shared_key(o, dispatch(t.psk), dispatch(t.identity))
        }
        // PSK gibt es im System nur für TLS 1.2. ECDHE dazu, damit ein später gestohlener Schlüssel
        // alte Mitschnitte nicht öffnet.
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!)
        sec_protocol_options_set_tls_resumption_enabled(o, false)
        sec_protocol_options_set_tls_tickets_enabled(o, false)

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let p = NWParameters(tls: tls, tcp: tcp)
        restrict(p, loopback: loopback)
        return p
    }

    /// Nur lokales Netz: kein Mobilfunk, kein Proxy, kein Gerät-zu-Gerät-Funk.
    static func restrict(_ p: NWParameters, loopback: Bool) {
        p.includePeerToPeer = false
        p.preferNoProxies = true
        if loopback { p.requiredInterfaceType = .loopback } else { p.prohibitedInterfaceTypes = [.cellular] }
    }

    private static func dispatch(_ d: Data) -> dispatch_data_t {
        d.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }

    static func map(_ e: NWError) -> LinkError {
        switch e {
        case .tls: return .wrongKey
        case .dns(let code) where code == -65570: return .denied // kDNSServiceErr_PolicyDenied
        case .posix(let c) where c == .ECANCELED: return .cancelled
        default: return .closed
        }
    }
}

/// Löst eine Continuation genau einmal auf (nur auf der Warteschlange des Besitzers benutzen).
private final class Once<T>: @unchecked Sendable {
    private var c: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { self.c = c }
    func finish(_ r: Result<T, Error>) { c?.resume(with: r); c = nil }
}

/// Eine Verbindung, die ganze Rahmen schickt und empfängt – immer mit Frist, damit nie etwas hängen bleibt.
final class LinkChannel: @unchecked Sendable {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "de.oskar.link")
    private var timer: DispatchWorkItem?
    private var timedOut = false
    private var closed = false

    init(_ c: NWConnection) { conn = c }

    convenience init(to endpoint: NWEndpoint, key: SymmetricKey, loopback: Bool = false) {
        self.init(NWConnection(to: endpoint, using: LinkTLS.parameters(keys: [key], loopback: loopback)))
    }

    /// Verbinden samt TLS-Handschlag.
    func open(within seconds: Double) async throws {
        deadline(seconds)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !closed else { return c.resume(throwing: LinkError.cancelled) }
                let once = Once(c)
                conn.stateUpdateHandler = { [weak self] s in
                    switch s {
                    case .ready: once.finish(.success(()))
                    case .failed(let e): once.finish(.failure(self?.reason(e) ?? LinkError.closed))
                    case .cancelled: once.finish(.failure(self?.reason(nil) ?? LinkError.closed))
                    case .waiting(let e):
                        // Falscher Schlüssel oder fehlende Erlaubnis bessert sich nicht durch Warten; alles andere
                        // (Name wird noch aufgelöst) darf bis zur Frist.
                        let why = LinkTLS.map(e)
                        if why == .wrongKey || why == .denied { once.finish(.failure(why)); self?.shut() }
                    default: break
                    }
                }
                conn.start(queue: queue)
            }
        }
    }

    /// Neue Frist ab jetzt; läuft sie ab, wird die Verbindung geschlossen.
    func deadline(_ seconds: Double) {
        queue.async { [self] in
            timer?.cancel()
            let t = DispatchWorkItem { [weak self] in self?.timedOut = true; self?.shut() }
            timer = t
            queue.asyncAfter(deadline: .now() + seconds, execute: t)
        }
    }

    func send(_ f: LinkFrame) async throws {
        let data = try f.encoded()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { [weak self] e in
                if let e { c.resume(throwing: self?.reason(e) ?? LinkError.closed) } else { c.resume() }
            })
        }
    }

    /// Nächster Rahmen – nur eine der erwarteten Arten.
    func receive(_ expected: LinkFrame.Kind...) async throws -> LinkFrame {
        let (kind, length) = try LinkFrame.header(try await read(LinkFrame.headerSize))
        guard expected.contains(kind) else { throw LinkError.malformed }
        return LinkFrame(kind, length == 0 ? Data() : try await read(length))
    }

    /// Warten, bis die Gegenseite auflegt (oder die Frist abläuft).
    func waitForClose() async { _ = try? await read(1) }

    func close() { queue.async { self.shut() } }

    private func shut() {
        guard !closed else { return }
        closed = true
        timer?.cancel(); timer = nil
        conn.cancel()
    }

    private func reason(_ e: NWError?) -> LinkError {
        if timedOut { return .timeout }
        if closed { return .cancelled }
        return e.map(LinkTLS.map) ?? .closed
    }

    private func read(_ n: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: n, maximumLength: n) { [weak self] data, _, _, e in
                if let data, data.count == n { c.resume(returning: data) } else { c.resume(throwing: self?.reason(e) ?? LinkError.closed) }
            }
        }
    }
}

/// Nimmt Verbindungen an und zeigt sich per Bonjour – mit ausgewürfeltem Dienstnamen, nie mit dem Namen des Nutzers.
final class LinkListener: @unchecked Sendable {
    enum State { case ready(port: UInt16), waiting, denied, failed }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "de.oskar.listener")
    private var active: [ObjectIdentifier: LinkChannel] = [:]
    private static let maxActive = 6

    /// `serve` bekommt die noch nicht geöffnete Verbindung; danach wird sie geschlossen.
    init(service: String, name: String, tags: [String] = [], keys: [SymmetricKey], loopback: Bool = false,
         onState: @escaping @Sendable (State) -> Void, serve: @escaping @Sendable (LinkChannel) async -> Void) throws {
        let p = LinkTLS.parameters(keys: keys, loopback: loopback)
        p.acceptLocalOnly = true
        listener = try NWListener(using: p)
        listener.service = NWListener.Service(name: name, type: service, domain: "local.",
                                              txtRecord: NWTXTRecord(["v": "\(LinkFrame.version)", "t": tags.joined()]))
        listener.stateUpdateHandler = { [weak listener] s in
            switch s {
            case .ready: onState(.ready(port: listener?.port?.rawValue ?? 0))
            case .waiting(let e): onState(LinkTLS.map(e) == .denied ? .denied : .waiting)
            case .failed(let e): onState(LinkTLS.map(e) == .denied ? .denied : .failed)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self, self.active.count < Self.maxActive else { c.cancel(); return }
            let ch = LinkChannel(c), id = ObjectIdentifier(ch)
            self.active[id] = ch
            Task {
                await serve(ch)
                ch.close()
                self.queue.async { self.active[id] = nil }
            }
        }
    }

    func start() { listener.start(queue: queue) }

    func stop() {
        queue.async { [self] in
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            active.values.forEach { $0.close() }
            active = [:]
        }
    }
}

/// Sucht einmalig nach einem Dienst und hört dann wieder auf – es läuft keine Dauersuche.
enum LinkBrowser {
    /// `match` bekommt Dienstname und Marken; die erste Runde mit Treffern gewinnt (kurz gesammelt).
    static func find<T: Sendable>(_ service: String, within seconds: Double, loopback: Bool = false,
                                  match: @escaping @Sendable (_ name: String, _ tags: String) -> T?) async throws -> [(NWEndpoint, T)] {
        let p = NWParameters()
        LinkTLS.restrict(p, loopback: loopback)
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: service, domain: "local."), using: p)
        let queue = DispatchQueue(label: "de.oskar.browser")
        defer { browser.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[(NWEndpoint, T)], Error>) in
                let once = Once(c)
                browser.stateUpdateHandler = { s in
                    switch s {
                    case .failed(let e), .waiting(let e):
                        if LinkTLS.map(e) == .denied { once.finish(.failure(LinkError.denied)) }
                        else if case .failed = s { once.finish(.failure(LinkError.notFound)) }
                    case .cancelled: once.finish(.failure(LinkError.cancelled))
                    default: break
                    }
                }
                browser.browseResultsChangedHandler = { results, _ in
                    let hits = results.compactMap { r -> (NWEndpoint, T)? in
                        guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let txt) = r.metadata,
                              let v = match(name, txt["t"] ?? "") else { return nil }
                        return (r.endpoint, v)
                    }
                    guard !hits.isEmpty else { return }
                    queue.asyncAfter(deadline: .now() + 0.2) { once.finish(.success(hits)) }
                }
                queue.asyncAfter(deadline: .now() + seconds) { once.finish(.failure(LinkError.notFound)) }
                browser.start(queue: queue)
            }
        } onCancel: { browser.cancel() }
    }
}

// MARK: - Abläufe

/// Gekoppelte Geräte sprechen miteinander. TLS-PSK lässt nur Schlüsselinhaber herein; die Begrüßung bindet
/// die Verbindung zusätzlich an genau ein Gerät und an frische Zufallswerte (keine Wiederholung alter Nachrichten).
enum LinkSession {
    /// Anrufer: begrüßen und Gegenseite prüfen.
    private static func greet(_ ch: LinkChannel, me: String, peer: String, key: SymmetricKey) async throws {
        let c = try await ch.receive(.challenge).decode(LinkChallenge.self)
        guard c.nonce.count == 32 else { throw LinkError.malformed }
        let mine = LinkCrypto.nonce()
        let parts = [c.nonce, mine, Data(me.utf8), Data(peer.utf8)]
        try await ch.send(LinkFrame(.hello, json: LinkHello(from: me, nonce: mine, mac: LinkCrypto.mac(key, "hello", parts))))
        let w = try await ch.receive(.welcome).decode(LinkWelcome.self)
        guard LinkCrypto.verify(w.mac, key, "welcome", parts) else { throw LinkError.wrongKey }
    }

    /// Verlauf übergeben; kehrt nur zurück, wenn die Gegenseite ihn bestätigt hat.
    static func deliver(_ state: HandoffState, over ch: LinkChannel, me: String, peer: String, key: SymmetricKey) async throws {
        try await ch.open(within: 6)
        try await greet(ch, me: me, peer: peer, key: key)
        ch.deadline(6)
        try await ch.send(LinkFrame(.state, json: state))
        let r = try await ch.receive(.ack, .refuse)
        if r.kind == .refuse {
            let no = try r.decode(LinkNo.self)
            throw LinkError.refused(LinkRefusal(rawValue: no.reason) ?? .busy)
        }
        guard try r.decode(LinkReceipt.self).id == state.id else { throw LinkError.malformed }
    }

    /// „Ich bin wieder hier“ – ohne jeden Inhalt.
    static func recall(over ch: LinkChannel, me: String, peer: String, key: SymmetricKey) async throws {
        try await ch.open(within: 6)
        try await greet(ch, me: me, peer: peer, key: key)
        let id = UUID()
        try await ch.send(LinkFrame(.recall, json: LinkReceipt(id: id)))
        guard try await ch.receive(.ack).decode(LinkReceipt.self).id == id else { throw LinkError.malformed }
    }

    /// Weckerauftrag; kehrt nur zurück, wenn das andere Gerät ihn wirklich gestellt hat. `sent`: ab da kann er dort sein.
    static func order(_ o: RemoteAlarm, over ch: LinkChannel, me: String, peer: String, key: SymmetricKey,
                      sent: @Sendable () async throws -> Void) async throws {
        try await ch.open(within: 6)
        try await greet(ch, me: me, peer: peer, key: key)
        // Beim ersten Mal fragt iOS dort den Nutzer noch um Erlaubnis
        ch.deadline(30)
        try await sent()
        try await ch.send(LinkFrame(.alarm, json: o))
        let r = try await ch.receive(.ack, .refuse)
        if r.kind == .refuse { throw LinkError.refused(LinkRefusal(rawValue: try r.decode(LinkNo.self).reason) ?? .busy) }
        guard try r.decode(LinkReceipt.self).id == o.id else { throw LinkError.malformed }
    }

    /// Angerufener. `check` entscheidet, ob OSKAR hier willkommen ist; `adopt` läuft erst, nachdem die Bestätigung raus ist.
    static func serve(_ ch: LinkChannel, me: String, keys: [String: SymmetricKey],
                      check: @Sendable (_ peer: String, HandoffState) async -> LinkRefusal?,
                      adopt: @Sendable (_ peer: String, HandoffState) async -> Void,
                      recalled: @Sendable (_ peer: String) async -> Void,
                      alarm: @Sendable (_ peer: String, RemoteAlarm) async -> LinkRefusal? = { _, _ in .notAllowed }) async throws {
        try await ch.open(within: 5)
        let nonce = LinkCrypto.nonce()
        try await ch.send(LinkFrame(.challenge, json: LinkChallenge(nonce: nonce)))
        let h = try await ch.receive(.hello).decode(LinkHello.self)
        guard h.nonce.count == 32, let key = keys[h.from] else { throw LinkError.untrusted }
        let parts = [nonce, h.nonce, Data(h.from.utf8), Data(me.utf8)]
        guard LinkCrypto.verify(h.mac, key, "hello", parts) else { throw LinkError.untrusted }
        try await ch.send(LinkFrame(.welcome, json: LinkWelcome(mac: LinkCrypto.mac(key, "welcome", parts))))
        ch.deadline(6)
        let f = try await ch.receive(.state, .recall, .alarm)
        if f.kind == .recall {
            try await ch.send(LinkFrame(.ack, json: try f.decode(LinkReceipt.self)))
            await recalled(h.from)
        } else if f.kind == .alarm {
            let o = try f.decode(RemoteAlarm.self)
            guard o.isValid() else { throw LinkError.malformed }
            ch.deadline(35)
            if let no = await alarm(h.from, o) {
                try await ch.send(LinkFrame(.refuse, json: LinkNo(id: o.id, reason: no.rawValue)))
            } else {
                try await ch.send(LinkFrame(.ack, json: LinkReceipt(id: o.id)))
            }
        } else {
            let s = try f.decode(HandoffState.self).validated()
            if let no = await check(h.from, s) {
                try await ch.send(LinkFrame(.refuse, json: LinkNo(id: s.id, reason: no.rawValue)))
            } else {
                try await ch.send(LinkFrame(.ack, json: LinkReceipt(id: s.id)))
                await adopt(h.from, s)
            }
        }
        await ch.waitForClose()
    }

    /// Koppeln: Gerät, das den Code zeigt.
    static func pairHost(_ ch: LinkChannel, me: String, kind: DeviceKind, code: SymmetricKey) async throws -> PairMath.Result {
        try await ch.open(within: 5)
        let (offer, mine) = PairMath.offer(id: me, kind: kind)
        try await ch.send(LinkFrame(.pairOffer, json: offer))
        let answer = try await ch.receive(.pairAnswer).decode(PairAnswer.self)
        let (confirm, result) = try PairMath.confirm(answer, offer: offer, mine: mine, code: code)
        try await ch.send(LinkFrame(.pairConfirm, json: confirm))
        await ch.waitForClose()
        return result
    }

    /// Koppeln: Gerät, auf dem der Code eingetippt wurde.
    static func pairGuest(_ ch: LinkChannel, me: String, kind: DeviceKind, code: SymmetricKey) async throws -> PairMath.Result {
        try await ch.open(within: 6)
        let offer = try await ch.receive(.pairOffer).decode(PairOffer.self)
        let (answer, result) = try PairMath.answer(to: offer, id: me, kind: kind, code: code)
        try await ch.send(LinkFrame(.pairAnswer, json: answer))
        try PairMath.finish(try await ch.receive(.pairConfirm).decode(PairConfirm.self), offer: offer, answer: answer, key: result.key)
        return result
    }
}
