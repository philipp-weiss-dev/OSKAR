import Foundation
import CryptoKit
import Network
import Observation
import Security
import simd
#if os(iOS)
import UIKit
#endif

extension Prefs {
    // Führender Unterstrich: `ProfileTransfer` lässt solche Schlüssel beim Export aus. Kennung, Kopplungen und
    // Zustimmungen gehören zu genau diesem Gerät und dürfen nicht mit dem Profil umziehen.
    private static var store: UserDefaults { .standard }

    /// „Ein Wesen, mehrere Geräte“ – aus, bis eingeschaltet. Vorher wird nichts gesucht und nichts angeboten.
    static var devicesOn: Bool {
        get { store.bool(forKey: "_devices.on") }
        set { store.set(newValue, forKey: "_devices.on") }
    }
    /// Kam OSKAR mitten im Gespräch herüber, darf er hier gleich das Mikrofon einschalten (Zustimmung je Gerät).
    static var devicesMic: Bool {
        get { store.bool(forKey: "_devices.mic") }
        set { store.set(newValue, forKey: "_devices.mic") }
    }
    /// Mac: beim Weggehen von selbst aufs Handy mitkommen.
    static var devicesFollow: Bool {
        get { store.bool(forKey: "_devices.follow") }
        set { store.set(newValue, forKey: "_devices.follow") }
    }
    /// iPhone: gekoppelter Mac darf hier Wecker stellen (und nur seine eigenen ändern).
    static var devicesAlarms: Bool {
        get { store.object(forKey: "_devices.acceptAlarms") as? Bool ?? true }
        set { store.set(newValue, forKey: "_devices.acceptAlarms") }
    }
    fileprivate static var linkedDevices: [LinkedDevice] {
        get { store.data(forKey: "_devices.peers").flatMap { try? JSONDecoder().decode([LinkedDevice].self, from: $0) } ?? [] }
        set { store.set(try? JSONEncoder().encode(newValue), forKey: "_devices.peers") }
    }
    /// Zufällige Kennung dieses Geräts – geht nur verschlüsselt an gekoppelte Geräte.
    fileprivate static var deviceID: String {
        if let id = store.string(forKey: "_devices.id") { return id }
        let id = UUID().uuidString
        store.set(id, forKey: "_devices.id")
        return id
    }
}

/// Ein gekoppeltes Gerät. Der Schlüssel dazu liegt in der Keychain, nicht hier.
struct LinkedDevice: Codable, Identifiable, Equatable {
    let id: String
    var kind: DeviceKind
    var added = Date()
}

/// Langzeitschlüssel der gekoppelten Geräte: einer je Gerät, bleibt auf diesem Gerät (nicht in Backups).
private enum LinkKeys {
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "de.oskar.assistant.devices",
         kSecAttrAccount as String: id]
    }

    static func get(_ id: String) -> SymmetricKey? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, d.count == 32 else { return nil }
        return SymmetricKey(data: d)
    }

    static func set(_ id: String, _ key: SymmetricKey) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        var q = query(id)
        q[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

/// Ein Wesen, mehrere Geräte: OSKAR fliegt hier aus dem Bild und taucht mitten im Gespräch auf dem anderen Gerät auf.
///
/// Verlässt sich nur auf das lokale Netz (siehe DeviceLink.swift). Erst wenn das andere Gerät bestätigt hat,
/// geht der Schwarm hier weg – sonst bleibt alles, wie es war. Empfangenes ist Gesprächskontext, nie eine Anfrage:
/// Es läuft nicht durch `AppModel.send` und kann deshalb kein Werkzeug auslösen.
@MainActor
@Observable
final class Handoff {
    static let shared = Handoff()

    enum Status: Equatable { case off, noPeers, starting, ready, waiting, denied, background }
    enum Pairing: Equatable {
        case idle
        case showing(code: String, until: Date)
        case searching
        case done(String)
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var pairing: Pairing = .idle
    private(set) var devices: [LinkedDevice] = Prefs.linkedDevices

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var keys: [String: SymmetricKey] = [:]
    @ObservationIgnored private var listener: LinkListener?
    /// Zählt Neustarts: Rückmeldungen eines schon beendeten Dienstes werden daran erkannt und verworfen.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var pairListener: LinkListener?
    @ObservationIgnored private var pairTask: Task<Void, Never>?
    @ObservationIgnored private var pairAttempts = 0
    @ObservationIgnored private var channel: LinkChannel?
    @ObservationIgnored private var recall: Task<Void, Never>?
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var seen = SeenTransfers()
    @ObservationIgnored private var foreground = true
    /// Auf welchem Gerät OSKAR gerade ist (nil = hier), und ob er von selbst gegangen ist.
    @ObservationIgnored private var away: (peer: String, byItself: Bool)?
    /// Hält den Schwarm fort, solange `away` gilt (siehe `keepAway`).
    @ObservationIgnored private var absence: Task<Void, Never>?
    /// Von welchem Gerät er zuletzt hierher kam – nur das darf ihn zurückrufen.
    @ObservationIgnored private var cameFrom: String?
    @ObservationIgnored private var lastUser = Date.distantPast
    @ObservationIgnored private var lastFollow = Date.distantPast

    /// Ist OSKAR gerade auf einem anderen Gerät?
    var isAway: Bool { away != nil }

    private static let codeLifetime: TimeInterval = 180
    private static let maxPairAttempts = 8
    private static let maxDevices = 8

    static var ownKind: DeviceKind {
        #if os(macOS)
        return .mac
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .phone
        #endif
    }

    /// Beim iPhone liegt der Mac „oben“, vom Mac aus das iPhone unten rechts auf dem Tisch.
    private static var edge: SIMD2<Float> { ownKind == .mac ? SIMD2(0.7, -1) : SIMD2(0, 1) }

    private init() {}

    // MARK: An und aus

    /// Einmal beim Start der App. Ohne Einschalten in den Einstellungen passiert nichts weiter.
    func start(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        #if os(iOS)
        foreground = UIApplication.shared.applicationState != .background
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Handoff.shared.setForeground(false) }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Handoff.shared.setForeground(true) }
        }
        #endif
        restart()
    }

    func setEnabled(_ on: Bool) {
        Prefs.devicesOn = on
        if !on {
            cancelPairing(); channel?.close()
            if away != nil { away = nil; SwarmSignal.shared.resetPresence() }
        }
        restart()
    }

    /// iOS: Im Hintergrund hält das System Verbindungen an – also sauber beenden statt halb offen zu bleiben.
    private func setForeground(_ now: Bool) {
        guard now != foreground || (now && status == .denied) else { return }
        foreground = now
        if !now { channel?.close(); cancelPairing() }
        restart()
    }

    private func restart() {
        failures = 0
        retry?.cancel(); retry = nil
        launch()
    }

    private func launch() {
        generation += 1
        let gen = generation
        listener?.stop(); listener = nil
        #if os(macOS)
        defer { PhoneAlarms.shared.refresh() } // auch nach Ausschalten oder Entkoppeln
        #endif
        guard Prefs.devicesOn else { status = .off; keys = [:]; return }
        guard foreground else { status = .background; return }
        guard !devices.isEmpty else { status = .noPeers; return }
        status = .starting
        let ids = devices.map(\.id)
        Task {
            // Keychain kann dauern (am Mac sogar nachfragen) – nicht auf dem Haupt-Thread
            let loaded = await Task.detached { ids.reduce(into: [String: SymmetricKey]()) { $0[$1] = LinkKeys.get($1) } }.value
            guard gen == self.generation else { return }
            self.keys = loaded
            self.listen(gen)
            #if os(macOS)
            PhoneAlarms.shared.refresh()
            #endif
        }
    }

    private func listen(_ gen: Int) {
        guard !keys.isEmpty else { status = .noPeers; return }
        let name = Self.serviceName(), me = Prefs.deviceID, keys = keys
        do {
            let l = try LinkListener(
                service: LinkService.link, name: name,
                tags: keys.values.map { LinkCrypto.tag($0, service: name, listener: me) }, keys: Array(keys.values),
                onState: { s in Task { @MainActor in Handoff.shared.listenerChanged(s, gen) } },
                serve: { ch in
                    try? await LinkSession.serve(
                        ch, me: me, keys: keys,
                        check: { peer, state in await Handoff.shared.check(peer, state) },
                        adopt: { peer, state in await Handoff.shared.adopt(state, from: peer) },
                        recalled: { peer in await Handoff.shared.recalled(by: peer) },
                        alarm: { peer, order in await Handoff.shared.accept(order, from: peer) })
                })
            listener = l
            l.start()
        } catch {
            listenerChanged(.failed, gen)
        }
    }

    private func listenerChanged(_ s: LinkListener.State, _ gen: Int) {
        guard gen == generation else { return }
        switch s {
        case .ready: status = .ready; failures = 0
        case .waiting: status = .waiting
        // Ohne Erlaubnis hilft kein Wiederholen – neuer Versuch beim nächsten Öffnen der App oder Umschalten
        case .denied: status = .denied
        case .failed:
            status = .waiting
            listener?.stop(); listener = nil
            let wait = [2.0, 5, 15, 60][min(failures, 3)]
            failures += 1
            retry?.cancel()
            retry = Task {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, gen == self.generation else { return }
                self.launch()
            }
        }
    }

    /// Ausgewürfelter Dienstname: kein Gerätename, bei jedem Start ein anderer.
    private static func serviceName() -> String {
        LinkCrypto.nonce(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Koppeln

    /// Einmal-Code zeigen und kurz auf das andere Gerät warten.
    func showCode() {
        cancelPairing()
        guard Prefs.devicesOn else { return }
        guard devices.count < Self.maxDevices else {
            pairing = .failed("Mehr als \(Self.maxDevices) Geräte gehen nicht."); return
        }
        let code = LinkCrypto.newCode(), key = LinkCrypto.codeKey(code), me = Prefs.deviceID, kind = Self.ownKind
        pairAttempts = 0
        do {
            let l = try LinkListener(
                service: LinkService.pair, name: Self.serviceName(), keys: [key],
                onState: { s in Task { @MainActor in Handoff.shared.pairListenerChanged(s, code) } },
                serve: { ch in
                    let r: Result<PairMath.Result, Error>
                    do { r = .success(try await LinkSession.pairHost(ch, me: me, kind: kind, code: key)) } catch { r = .failure(error) }
                    await Handoff.shared.pairAttempt(r, code)
                })
            pairListener = l
            pairing = .showing(code: LinkCrypto.grouped(code), until: Date().addingTimeInterval(Self.codeLifetime))
            l.start()
            pairTask = Task {
                try? await Task.sleep(for: .seconds(Self.codeLifetime))
                guard !Task.isCancelled else { return }
                self.endPairing(.failed("Der Code ist abgelaufen."))
            }
        } catch {
            pairing = .failed("Koppeln geht gerade nicht – bist du im WLAN?")
        }
    }

    private func isShowing(_ code: String) -> Bool {
        if case .showing(let c, let until) = pairing { return c == LinkCrypto.grouped(code) && Date() < until }
        return false
    }

    private func pairListenerChanged(_ s: LinkListener.State, _ code: String) {
        guard isShowing(code) else { return }
        switch s {
        case .denied: endPairing(.failed(LinkError.denied.localizedDescription))
        case .failed: endPairing(.failed("Koppeln geht gerade nicht – bist du im WLAN?"))
        case .ready, .waiting: break
        }
    }

    /// Jeder Versuch zählt; der erste gelungene oder zu viele misslungene beenden den Code.
    private func pairAttempt(_ r: Result<PairMath.Result, Error>, _ code: String) {
        guard isShowing(code) else { return }
        switch r {
        case .success(let p): endPairing(add(p))
        case .failure:
            pairAttempts += 1
            if pairAttempts >= Self.maxPairAttempts { endPairing(.failed("Zu viele falsche Versuche – der Code gilt nicht mehr.")) }
        }
    }

    /// Code vom anderen Gerät eingegeben.
    func enterCode(_ typed: String) {
        cancelPairing()
        guard Prefs.devicesOn else { return }
        guard let code = LinkCrypto.normalize(typed) else {
            pairing = .failed("Der Code hat \(LinkCrypto.codeLength) Buchstaben und Ziffern."); return
        }
        guard devices.count < Self.maxDevices else { pairing = .failed("Mehr als \(Self.maxDevices) Geräte gehen nicht."); return }
        pairing = .searching
        let me = Prefs.deviceID, kind = Self.ownKind
        pairTask = Task {
            var end: Pairing = .failed("Kein Gerät gefunden, das gerade einen Code zeigt. Beide müssen im selben WLAN sein.")
            do {
                let key = LinkCrypto.codeKey(code)
                let found = try await LinkBrowser.find(LinkService.pair, within: 6) { name, _ in name }
                for (endpoint, _) in found.prefix(4) {
                    let ch = LinkChannel(to: endpoint, key: key)
                    self.channel = ch
                    defer { ch.close() }
                    do {
                        let r = try await LinkSession.pairGuest(ch, me: me, kind: kind, code: key)
                        guard !Task.isCancelled else { return }
                        end = self.add(r)
                        break
                    } catch {
                        end = .failed("Der Code stimmt nicht oder ist abgelaufen.")
                    }
                }
            } catch LinkError.denied {
                end = .failed(LinkError.denied.localizedDescription)
            } catch {}
            guard !Task.isCancelled else { return }
            self.endPairing(end)
        }
    }

    func cancelPairing() {
        if case .searching = pairing { channel?.close() }
        endPairing(.idle)
    }

    private func endPairing(_ p: Pairing) {
        pairTask?.cancel(); pairTask = nil
        pairListener?.stop(); pairListener = nil
        pairing = p
    }

    private func add(_ r: PairMath.Result) -> Pairing {
        guard LinkKeys.set(r.peerID, r.key) else { return .failed("Der Schlüssel ließ sich nicht sicher speichern.") }
        devices.removeAll { $0.id == r.peerID }
        devices.append(LinkedDevice(id: r.peerID, kind: r.peerKind))
        Prefs.linkedDevices = devices
        restart()
        return .done("\(r.peerKind.label) gekoppelt.")
    }

    /// Schlüssel löschen – das andere Gerät kommt danach nicht mehr herein.
    func unpair(_ id: String) {
        LinkKeys.delete(id)
        keys[id] = nil
        devices.removeAll { $0.id == id }
        Prefs.linkedDevices = devices
        if away?.peer == id { away = nil; SwarmSignal.shared.resetPresence() }
        if cameFrom == id { cameFrom = nil }
        channel?.close()
        restart()
    }

    // MARK: Hinübergehen

    /// „Komm mit aufs Handy“. In `send` vor `userIsHere` aufrufen, sonst rief er sich zurück und ginge zugleich fort. nil = nicht zuständig (dann beantwortet das Modell die Bemerkung ganz normal).
    func command(_ text: String, speak: Bool) async -> String? {
        guard let model, let wish = HandoffIntent.match(text) else { return nil }
        let en = Prefs.language.hasPrefix("en")
        func say(_ t: String) async -> String {
            userIsHere() // er bleibt – war er noch drüben, holt ihn der Zuruf zurück
            model.lines.append(.init(role: .oskar, text: t))
            if speak { await SpeechOutput.shared.speak(t) }
            return t
        }
        let targets = devices.filter { wish.fits($0.kind) }
        if wish == .any, !Prefs.devicesOn || targets.isEmpty { return nil }
        guard Prefs.devicesOn else {
            return await say(en ? "Moving between devices is still off. You can turn it on in Settings under Devices."
                                : "Das Mitkommen ist noch aus. Du kannst es in den Einstellungen unter Geräte einschalten.")
        }
        if targets.isEmpty {
            if wish.fits(Self.ownKind) { return await say(en ? "I'm already here." : "Ich bin doch schon hier.") }
            return await say(en ? "I don't know that device yet. Pair it in Settings under Devices."
                                : "Das Gerät kenne ich noch nicht. Kopple es in den Einstellungen unter Geräte.")
        }
        guard !inFlight else { return await say(en ? "I'm on my way already." : "Bin schon unterwegs.") }

        // Der Satz selbst („komm mit“) gehört nicht mit hinüber
        let state = snapshot(model, dropping: text)
        model.isBusy = true
        model.status = en ? "On my way …" : "Gehe rüber …"
        SwarmSignal.shared.mode = .thinking
        do {
            let peer = try await transfer(state, to: targets, wake: true)
            model.isBusy = false; model.status = ""
            SwarmSignal.shared.mode = .idle
            left(to: peer.id, byItself: false)
            let note = en ? "Continuing on the \(peer.kind.label)." : "Weiter \(peer.kind.there)."
            model.lines.append(.init(role: .system, text: note))
            if model.voiceMode { model.stopConversation() }
            return note
        } catch {
            model.isBusy = false; model.status = ""
            SwarmSignal.shared.mode = .idle
            #if os(macOS)
            if !en, error as? LinkError == .notFound, let why = wakeProblem { return await say("Ich bleibe hier. " + why) }
            #endif
            return await say(Self.apology(error, english: en))
        }
    }

    private static func apology(_ error: Error, english: Bool) -> String {
        guard english else { return "Ich bleibe hier. " + ((error as? LinkError) ?? .closed).localizedDescription }
        return switch error as? LinkError {
        case .notFound: "I'll stay here. I can't find the other device – OSKAR has to be open there, on the same Wi-Fi."
        case .denied: "I'll stay here. I'm not allowed to use the local network."
        case .refused(.busy): "I'll stay here. I'm still busy over there."
        case .refused(.guarded): "I'll stay here. Nobody I trust is at the Mac right now."
        default: "I'll stay here. The connection didn't work."
        }
    }

    /// Mac: Abwesenheit steht fest (`PresenceWatch.onAway`, kommt mehrfach). Vor dem Beenden des Gesprächs aufrufen –
    /// danach wären Persona und Gesprächsmodus schon zurückgesetzt. Misslingt es, passiert einfach nichts.
    func leftByPresence() {
        guard Prefs.devicesOn, Prefs.devicesFollow, let model, away == nil, !inFlight, !model.isBusy, model.simulation == nil,
              Date().timeIntervalSince(lastFollow) > 60 else { return }
        let targets = devices.filter { $0.kind != .mac }
        // Nur ein laufendes Gespräch mitnehmen, nicht irgendeines von heute Morgen
        guard !targets.isEmpty, model.voiceMode || Date().timeIntervalSince(lastUser) < 600 else { return }
        lastFollow = Date()
        let state = snapshot(model, dropping: nil)
        guard !state.lines.isEmpty else { return }
        Task {
            guard let peer = try? await self.transfer(state, to: targets) else { return }
            self.left(to: peer.id, byItself: true)
            model.lines.append(.init(role: .system, text: "Weiter \(peer.kind.there)."))
            if model.voiceMode { model.stopConversation() }
        }
    }

    private func left(to peer: String, byItself: Bool) {
        away = (peer, byItself)
        cameFrom = nil
        SwarmSignal.shared.depart(toward: Self.edge)
        keepAway()
    }

    /// Der Schwarm kommt nach `SwarmSignal.longestAbsence` von selbst zurück. Solange OSKAR wirklich drüben ist, wird das hier
    /// immer wieder hinausgeschoben; endet die Übergabe oder bleibt dieser Takt aus, ist er bald wieder zu sehen.
    private func keepAway() {
        absence?.cancel()
        absence = Task {
            while !Task.isCancelled, let a = self.away {
                guard Prefs.devicesOn, self.devices.contains(where: { $0.id == a.peer }) else {
                    self.away = nil
                    SwarmSignal.shared.resetPresence()
                    return
                }
                SwarmSignal.shared.stayAway()
                try? await Task.sleep(for: .seconds(SwarmSignal.longestAbsence / 3))
            }
        }
    }

    /// Suchen, verbinden, übergeben. Geht nur die Bestätigung verloren, einmal mit derselben Kennung wiederholen –
    /// das andere Gerät übernimmt sie nicht doppelt.
    /// `wake`: OSKAR drüben notfalls öffnen – nur, wenn der Nutzer es gerade ausdrücklich will.
    private func transfer(_ state: HandoffState, to targets: [LinkedDevice], wake: Bool = false) async throws -> LinkedDevice {
        inFlight = true
        defer { inFlight = false; channel = nil }
        // Ein noch laufendes „bin wieder da“ darf die Übergabe nicht überholen
        recall?.cancel()
        await recall?.value
        recall = nil
        let me = Prefs.deviceID, wanted = keys.filter { k in targets.contains { $0.id == k.key } }
        let hits: [(NWEndpoint, String)]
        do { hits = try await find(wanted, waking: wake ? targets.first { $0.kind != .mac }?.kind : nil) } catch LinkError.denied { status = .denied; throw LinkError.denied }
        var last: Error = LinkError.notFound
        for (endpoint, id) in hits {
            guard let key = wanted[id], let peer = targets.first(where: { $0.id == id }) else { continue }
            for attempt in 0..<2 {
                // Zwischendurch abgeschaltet, entkoppelt oder im Hintergrund? Dann nichts mehr schicken.
                guard Prefs.devicesOn, foreground, keys[id] != nil else { throw LinkError.cancelled }
                let ch = LinkChannel(to: endpoint, key: key)
                channel = ch
                defer { ch.close() }
                do {
                    try await LinkSession.deliver(state, over: ch, me: me, peer: id, key: key)
                    return peer
                } catch {
                    last = error
                    guard attempt == 0, [.closed, .timeout].contains(error as? LinkError) else { break }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
        throw last
    }

    // MARK: Wecker

    /// Zuletzt gekoppeltes iPhone, falls das Mitkommen eingeschaltet ist.
    var phone: String? { Prefs.devicesOn ? devices.last { $0.kind == .phone }?.id : nil }

    /// Weckerauftrag übergeben. Unabhängig vom Hinübergehen – OSKAR bleibt, wo er ist.
    func deliver(_ order: RemoteAlarm, to peer: String, wake: Bool = false, sent: @escaping @MainActor () throws -> Void) async throws {
        guard Prefs.devicesOn, let key = keys[peer] else { throw LinkError.notFound }
        guard let hit = try await find([peer: key], waking: wake ? devices.first { $0.id == peer }?.kind : nil).first else { throw LinkError.notFound }
        guard Prefs.devicesOn, keys[peer] != nil else { throw LinkError.cancelled }
        let ch = LinkChannel(to: hit.0, key: key)
        defer { ch.close() }
        try await LinkSession.order(order, over: ch, me: Prefs.deviceID, peer: peer, key: key) { try await sent() }
    }

    private func accept(_ order: RemoteAlarm, from peer: String) async -> LinkRefusal? {
        guard Prefs.devicesOn, foreground, keys[peer] != nil, devices.contains(where: { $0.id == peer && $0.kind == .mac }) else { return .notAllowed }
        return await AlarmInbox.accept(order, from: peer)
    }

    /// Stille Zeile im Chat, damit sichtbar ist, was ein anderes Gerät hier getan hat.
    func note(_ text: String) { model?.lines.append(.init(role: .system, text: text)) }

    /// Warum sich OSKAR auf dem anderen Gerät zuletzt nicht öffnen ließ (nil = ließ sich öffnen oder war schon da).
    @ObservationIgnored private(set) var wakeProblem: String?

    /// Suchen und, falls gewünscht und nicht da, OSKAR auf dem iPhone oder iPad vom Mac aus öffnen.
    private func find(_ keys: [String: SymmetricKey], waking kind: DeviceKind?) async throws -> [(NWEndpoint, String)] {
        wakeProblem = nil
        #if os(macOS)
        if let kind, kind != .mac, PhoneLauncher.isAvailable, !keys.isEmpty {
            do { return try await Self.find(keys, within: 1.5) } catch LinkError.notFound {}
            let o = await PhoneLauncher.openOskar(on: kind)
            guard o.isOpen else { wakeProblem = o.reason(kind); throw LinkError.notFound }
            return try await Self.find(keys, within: 8)
        }
        #endif
        return try await Self.find(keys)
    }

    #if os(macOS)
    /// Ist OSKAR auf dem gekoppelten Gerät erreichbar? Öffnet ihn dort, falls nötig.
    func reach(_ peer: String) async -> Bool {
        guard Prefs.devicesOn, let key = keys[peer] else { return false }
        return (try? await find([peer: key], waking: devices.first { $0.id == peer }?.kind))?.isEmpty == false
    }
    #endif

    private static func find(_ keys: [String: SymmetricKey], within seconds: Double = 5) async throws -> [(NWEndpoint, String)] {
        guard !keys.isEmpty else { throw LinkError.notFound }
        return try await LinkBrowser.find(LinkService.link, within: seconds) { name, tags in
            keys.first { tags.contains(LinkCrypto.tag($0.value, service: name, listener: $0.key)) }?.key
        }.map { ($0.0, $0.1) }
    }

    // MARK: Zurückkommen

    /// Der Nutzer tippt oder spricht hier: War OSKAR weg, kommt er sofort zurück und sagt dem anderen Gerät Bescheid.
    /// Aufrufen bei jeder echten Eingabe an OSKAR – billig, wenn er ohnehin hier ist.
    func userIsHere() {
        lastUser = Date()
        guard let a = away else { return }
        SwarmSignal.shared.resetPresence()
        #if os(macOS)
        // Tippt jemand Fremdes am Mac, soll er OSKAR nicht vom Handy wegholen. Stellt sich die Person gleich als
        // vertraut heraus, holt `cameBack` das nach.
        if PresenceWatch.shared.blocksHandsFree { away = (a.peer, true); return }
        #endif
        comeBack(from: a.peer)
    }

    /// Mac: vertraute Person ist zurück (`PresenceWatch.onTrustedReturn`). War OSKAR ihr von selbst gefolgt, kommt er
    /// auch von selbst wieder; hat sie ihn ausdrücklich fortgeschickt, bleibt er drüben, bis sie ihn hier anspricht.
    func cameBack() {
        guard let a = away, a.byItself else { return }
        SwarmSignal.shared.resetPresence()
        comeBack(from: a.peer)
    }

    /// Dem anderen Gerät Bescheid sagen (ohne Inhalt) – klappt es nicht, ist er trotzdem hier.
    private func comeBack(from peer: String) {
        away = nil
        cameFrom = peer
        guard Prefs.devicesOn, let key = keys[peer] else { return }
        let me = Prefs.deviceID
        recall?.cancel()
        recall = Task {
            guard let hit = try? await Self.find([peer: key]).first, !Task.isCancelled else { return }
            let ch = LinkChannel(to: hit.0, key: key)
            defer { ch.close() }
            try? await LinkSession.recall(over: ch, me: me, peer: peer, key: key)
        }
    }

    private func recalled(by peer: String) {
        // Nur das Gerät, von dem er kam, darf ihn zurückholen – und nur einmal
        guard cameFrom == peer, let model else { return }
        left(to: peer, byItself: false)
        if model.voiceMode { model.stopConversation() }
    }

    // MARK: Ankommen

    private func check(_ peer: String, _ state: HandoffState) -> LinkRefusal? {
        if seen.contains(state.id) { return nil } // schon übernommen, nur die Bestätigung fehlte
        guard let model, Prefs.devicesOn, foreground, keys[peer] != nil, !inFlight else { return .busy }
        #if os(macOS)
        if PresenceWatch.shared.blocksHandsFree { return .guarded }
        #else
        if CameraRemote.shared.isOpen { return .busy }
        #endif
        let occupied = model.isBusy || model.isListening || model.voiceMode || model.haruActive || model.simulation != nil
            || CopilotSession.shared.active || SpeechOutput.shared.isSpeaking
        return occupied ? .busy : nil
    }

    private func adopt(_ s: HandoffState, from peer: String) {
        guard let model, seen.insert(s.id) else { return }
        away = nil
        cameFrom = peer
        // Dieselbe Persona, falls es sie hier gibt – sonst bleibt, wer gerade da ist
        if let p = Personas.all.first(where: { $0.id == s.personaID })
            ?? Personas.all.first(where: { !$0.isDefault && String($0.name.prefix(60)) == s.personaName }) { model.switchPersona(to: p.id) }
        let kind = devices.first { $0.id == peer }?.kind ?? .mac
        let en = s.language.hasPrefix("en")
        // Auf dem Rückweg sind frühere Zeilen schon da – nur das Neue ergänzen
        let known = Set(model.lines.map(\.id))
        let fresh = s.lines.filter { !known.contains($0.id) }
        model.lines.append(.init(role: .system, text: en ? "Came over from the \(kind.label)." : "Vom \(kind.label) herübergekommen."))
        model.lines += fresh.map { ChatLine(role: $0.user ? .user : .oskar, text: $0.text, id: $0.id) }
        if !fresh.isEmpty { model.adoptContext(HandoffState.contextNote(fresh, persona: s.personaName)) }

        SwarmSignal.shared.arrive(from: Self.edge)
        let hello = en ? ["Here I am.", "Alright, I'm here.", "Here I am. Go on."].randomElement()!
                       : ["So, da bin ich.", "Hier bin ich.", "Da bin ich. Machen wir weiter."].randomElement()!
        model.lines.append(.init(role: .oskar, text: hello))
        Task {
            await model.greetArrival(hello)
            // Mikrofon nur mit Zustimmung auf diesem Gerät – und nur, wenn inzwischen nichts anderes läuft.
            // `startConversation` prüft am Mac selbst noch einmal, wer davorsitzt.
            guard s.voice, Prefs.devicesMic, self.cameFrom == peer, self.foreground,
                  !model.isBusy, !model.isListening, !model.voiceMode else { return }
            model.startConversation()
            if ([Prefs.language] + Prefs.listenLanguages).contains(s.language) { SpeechOutput.lastReplyLanguage = s.language }
        }
    }

    // MARK: Was mitkommt

    private func snapshot(_ model: AppModel, dropping command: String?) -> HandoffState {
        var lines = Self.visible(model.lines)
        if let command, lines.last?.user == true, lines.last?.text == command { lines.removeLast() }
        let p = Personas.active
        let spoken = model.voiceMode ? SpeechOutput.lastReplyLanguage : nil
        return HandoffState(id: UUID(), personaID: p.id, personaName: String(p.name.prefix(60)), language: spoken ?? Prefs.language,
                            voice: model.voiceMode, lines: HandoffState.trimmed(lines))
    }

    /// Nur, was Nutzer und OSKAR sichtbar gesagt haben. Werkzeug-Schritte, Systemzeilen, alles mit Fotos und alles, was als
    /// `localOnly` markiert ist (Willkommen, „Wo war ich?“), fallen weg.
    /// Rewind bleibt auf dem Mac: Ab der ersten Rewind-Abfrage kann jede Antwort daraus schöpfen (sie steht im Verlauf des
    /// Modells) – darum gehen ab da bis zum nächsten neuen Gespräch nur noch die Sätze des Nutzers mit.
    static func visible(_ all: [ChatLine]) -> [HandoffState.Line] {
        var out: [HandoffState.Line] = [], rewind = false
        for l in all {
            if l.step?.name == "rewind" { rewind = true }
            guard l.photos.isEmpty, !l.localOnly else { continue }
            switch l.role {
            case .user: out.append(.init(id: l.id, user: true, text: Secrets.mask(l.text, source: "Gespräch")))
            case .oskar where !rewind:
                let plain = EmotionText(l.text).plain.replacingOccurrences(of: Emotion.silentMarker, with: "")
                out.append(.init(id: l.id, user: false, text: Secrets.mask(plain, source: "Gespräch")))
            default: break
            }
        }
        return out
    }
}
