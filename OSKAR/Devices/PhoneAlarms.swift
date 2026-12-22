import Foundation
import Observation
import Network
#if os(macOS)
import AppKit
#endif

extension WakeAlarm {
    /// Als Auftrag für das andere Gerät. Einmalige brauchen einen festen Tag.
    func remote(revision: Int) -> RemoteAlarm {
        RemoteAlarm(id: UUID(), alarmID: id, op: .set, revision: revision, hour: hour, minute: minute, days: days.sorted(),
                    day: isOnce ? RemoteAlarm.dayText(date ?? nextFire() ?? Date()) : nil,
                    label: HandoffState.clean(String(label.prefix(RemoteAlarm.maxLabel - 2)), limit: RemoteAlarm.maxLabel - 2),
                    briefing: briefing, safeWake: safeWake)
    }

    init(_ o: RemoteAlarm) {
        self.init(id: o.alarmID, hour: o.hour, minute: o.minute, days: o.days, date: o.day.flatMap { RemoteAlarm.date($0) },
                  label: o.label, enabled: true, safeWake: o.safeWake, briefing: o.briefing)
    }
}

#if os(macOS)
/// Wecker, die vom Mac aus auf dem gekoppelten iPhone gestellt werden. Dort klingelt sie das System – auch bei
/// schlafendem Mac und beendeter App. Übertragen geht nur, solange OSKAR auf dem iPhone offen ist.
///
/// Damit nie einer ausfällt, klingelt der Mac, bis das iPhone bestätigt hat: Ein wartender Auftrag hat hier einen ganz
/// normalen Wecker mit derselben Kennung, der erst nach der Bestätigung verschwindet.
@MainActor
@Observable
final class PhoneAlarms {
    static let shared = PhoneAlarms()

    private(set) var entries: [RemoteAlarmEntry] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: Self.key) }
    }
    // Führender Unterstrich: zieht nicht mit dem Profil um, gehört zur Kopplung dieses Macs
    private static let key = "_devices.alarms"

    /// Nachricht für den Chat, wenn ein wartender Auftrag später doch ankam.
    @ObservationIgnored var report: ((String) -> Void)?
    @ObservationIgnored private var watcher: LinkWatcher?
    @ObservationIgnored private var sending = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryAt = Date.distantFuture
    @ObservationIgnored private var failures = 0

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let l = try? JSONDecoder().decode([RemoteAlarmEntry].self, from: d) { entries = l }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // Eine Suche von vor dem Ruhezustand meldet sich nicht verlässlich wieder
            MainActor.assumeIsolated { PhoneAlarms.shared.watcher?.stop(); PhoneAlarms.shared.watcher = nil; PhoneAlarms.shared.refresh() }
        }
    }

    // MARK: Befehle

    /// Satz mit „auf dem iPhone“ (die Ortsangabe ist schon heraus). nil = kein eindeutiger Weckerbefehl → Modell.
    func handle(_ text: String) async -> String? {
        if let r = AlarmControl.matchTimer(text) {
            // Das iPhone kennt nur volle Minuten, und bis zur Übergabe wäre er fast um
            if (r.seconds ?? r.minutes * 60) < 120 {
                let reply = await AlarmControl.runTimer(r)
                return reply.hasPrefix("Okay") ? reply + " So kurze Timer laufen am Mac, nicht auf dem iPhone." : reply
            }
            let due = Self.wholeMinute(Date().addingTimeInterval(Double(r.seconds ?? r.minutes * 60)))
            let c = Calendar.current.dateComponents([.hour, .minute], from: due)
            return AlarmControl.confirm(await put(WakeAlarm(hour: c.hour ?? 0, minute: c.minute ?? 0, days: [], date: Calendar.current.startOfDay(for: due),
                                       label: "Timer \(r.short)", briefing: r.briefing, wakeUp: r.wakeUp ? true : nil)))
        }
        if let e = AlarmControl.matchEdit(text) {
            return AlarmControl.confirm(await run(action: e.action, time: e.time, repeatRule: e.repeatRule, date: e.date, label: e.label, newTime: e.newTime))
        }
        if let r = AlarmControl.matchSet(text) {
            return AlarmControl.confirm(await run(action: "set", time: r.time, repeatRule: r.repeatRule, date: r.date, label: nil, newTime: nil,
                                                  briefing: r.briefing, safeWake: r.safeWake))
        }
        return nil
    }

    /// Das iPhone stellt nur auf volle Minuten – die nächstgelegene, wie dort auch.
    private static func wholeMinute(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded() * 60) }

    /// Wie `AlarmControl.run`, nur für das iPhone (Direktbefehle und Werkzeug `manage_alarms` mit device = iphone).
    func run(action: String, time: String?, repeatRule: String?, date: String?, label: String?, newTime: String?,
             briefing: Bool? = nil, safeWake: Bool = false) async -> String {
        prune()
        switch action.lowercased() {
        case "list": return listText ?? "Vom Mac aus ist auf dem iPhone kein Wecker gestellt. Was du dort selbst gestellt hast, sehe ich hier nicht."
        case "set":
            guard let (h, m) = time.flatMap(AlarmControl.parseTime) else { return "Fehler: Uhrzeit fehlt (HH:mm)." }
            var a = WakeAlarm(hour: h, minute: m)
            if let d = AlarmControl.parseDate(date) { a.days = []; a.date = d } else { a.days = AlarmControl.parseDays(repeatRule ?? "") ?? [] }
            a.label = label ?? ""; a.briefing = briefing ?? false; a.safeWake = safeWake
            return await put(a)
        case "change", "safewake_on", "safewake_off", "briefing_on", "briefing_off":
            let hits = find(time)
            guard hits.count == 1, var a = current(hits[0]) else { return missing(time, hits.count) }
            switch action.lowercased() {
            case "safewake_on": a.safeWake = true
            case "safewake_off": a.safeWake = false
            case "briefing_on": a.briefing = true
            case "briefing_off": a.briefing = false
            default:
                let before = a
                if let (h, m) = newTime.flatMap(AlarmControl.parseTime) { a.hour = h; a.minute = m }
                if let d = AlarmControl.parseDate(date) { a.days = []; a.date = d }
                else if let r = repeatRule, let days = AlarmControl.parseDays(r) { a.days = days; a.date = nil }
                if let l = label?.trimmingCharacters(in: .whitespaces) { a.label = ["-", "keine", "ohne", "leer"].contains(l.lowercased()) ? "" : l }
                if let b = briefing { a.briefing = b }
                guard a != before else { return "Fehler: Was soll am Wecker \(a.timeText) auf dem iPhone geändert werden?" }
            }
            return await put(a)
        case "delete", "disable":
            let hits = find(time)
            guard hits.count == 1 || (time == "*" && !hits.isEmpty) else { return missing(time, hits.count) }
            var last = ""
            for e in hits { last = await remove(e.id) }
            return last
        case "enable": return "Fehler: Einen Wecker auf dem iPhone kann ich von hier nicht wieder einschalten, nur neu stellen."
        case "stop_followups": return "Fehler: Nachwecker auf dem iPhone stoppst du direkt dort."
        default: return "Fehler: unbekannte Aktion „\(action)“."
        }
    }

    /// Neu stellen oder ändern: erst am Mac sichern, dann übergeben.
    func put(_ alarm: WakeAlarm) async -> String {
        var a = alarm
        a.enabled = true; a.exact = nil
        if a.isOnce, a.date == nil { a.date = a.nextFire().map { Calendar.current.startOfDay(for: $0) } }
        guard a.nextFire() != nil else { return "Fehler: Dieser Zeitpunkt liegt in der Vergangenheit." }
        guard let peer = entries.first(where: { $0.id == a.id })?.peer ?? Handoff.shared.phone else {
            await AlarmStore.shared.upsert(a)
            guard AlarmStore.shared.lastError.isEmpty else { return "Fehler: \(AlarmStore.shared.lastError)" }
            return done(a, "\(Prefs.devicesOn ? "Dein iPhone ist noch nicht gekoppelt" : "Die Verbindung zum iPhone ist ausgeschaltet"), deshalb klingelt der Mac um \(a.timeText), \(a.repeatText). Ändern kannst du das in den Einstellungen unter Geräte." + MacAlarms.shared.riskNote(a))
        }
        await AlarmStore.shared.upsert(a)
        guard AlarmStore.shared.lastError.isEmpty else { return "Fehler: \(AlarmStore.shared.lastError)" }
        // Erst jetzt nachsehen: Während des Stellens kann schon eine Übergabe mit neuerer Nummer gelaufen sein
        let old = entries.first { $0.id == a.id }
        let e = RemoteAlarmEntry(order: a.remote(revision: (old?.order.revision ?? 0) + 1), peer: peer, state: .pending, thereUntil: old?.thereUntil, confirmed: old?.confirmed)
        entries.removeAll { $0.id == a.id }
        entries.append(e)
        let why = await deliverNow(a.id)
        let now = entries.first { $0.id == a.id }
        guard now != nil, now?.order.op == .set else { return "Der Wecker \(a.timeText) wurde inzwischen gelöscht." }
        if now?.state == .confirmed {
            return done(a, "Steht auf dem iPhone: \(a.timeText), \(a.repeatText)\(a.briefing ? ", mit Briefing" : "")\(a.safeWake ? ", mit SafeWake" : "").")
        }
        let stillOld = now?.maybeThere == true && now?.confirmed != nil ? " Auf dem iPhone gilt so lange noch der alte Stand." : ""
        return done(a, "Noch nicht auf dem iPhone: \(why) Bis dahin klingelt der Mac um \(a.timeText), \(a.repeatText).\(stillOld)" + MacAlarms.shared.riskNote(a))
    }

    func remove(_ id: UUID) async -> String {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return "Fehler: Diesen Wecker kenne ich nicht." }
        let time = WakeAlarm(entries[i].order).timeText
        // Drüben gilt noch der bestätigte Stand, nicht eine wartende Änderung
        let there = WakeAlarm(entries[i].confirmed ?? entries[i].order).timeText
        AlarmStore.shared.delete(id)
        guard entries[i].maybeThere else { entries.remove(at: i); refresh(); return "Wecker \(time) gelöscht." }
        // Die Zeiten bleiben im Auftrag stehen, damit die Liste sie weiter zeigen kann
        if entries[i].order.op != .remove {
            entries[i].order.op = .remove; entries[i].order.id = UUID(); entries[i].order.revision += 1
        }
        entries[i].state = .pending
        let why = await deliverNow(id)
        return entries.contains { $0.id == id }
            ? "Achtung, der Wecker ist auf dem iPhone noch nicht gelöscht: \(why) Bis dahin klingelt er dort um \(there)."
            : "Wecker \(time) auf dem iPhone gelöscht."
    }

    private func done(_ a: WakeAlarm, _ text: String) -> String {
        AlarmControl.setThisTurn.append((a.timeText, text))
        return text
    }

    // MARK: Nachsehen

    /// Der gültige Stand: solange er wartet, der Wecker am Mac, sonst der bestätigte Auftrag.
    func current(_ e: RemoteAlarmEntry) -> WakeAlarm? {
        guard e.order.op == .set else { return nil }
        return e.state == .pending ? AlarmStore.shared.alarm(id: e.id) ?? WakeAlarm(e.order) : WakeAlarm(e.order)
    }

    /// Klingelt dieser Wecker nur hier, bis das iPhone ihn hat?
    func isWaiting(_ id: UUID) -> Bool { entries.contains { $0.id == id && $0.state == .pending } }

    var waitingIDs: Set<UUID> { Set(entries.filter { $0.state == .pending }.map(\.id)) }

    private func find(_ time: String?) -> [RemoteAlarmEntry] {
        let all = entries.filter { $0.order.op == .set }
        if time == "*" { return all }
        guard let (h, m) = time.flatMap(AlarmControl.parseTime) else { return all }
        return all.filter { e in current(e).map { $0.hour == h && $0.minute == m } ?? false }
    }

    private func missing(_ time: String?, _ count: Int) -> String {
        count > 1 ? "Fehler: Welchen Wecker auf dem iPhone meinst du? \(listText ?? "")"
            : "Fehler: Ich finde keinen vom Mac aus gestellten iPhone-Wecker\(time.map { " für \($0)" } ?? ""). Was du am iPhone selbst gestellt hast, kann ich nur dort ändern."
    }

    var listText: String? {
        prune()
        guard !entries.isEmpty else { return nil }
        return "Vom Mac aus fürs iPhone: " + entries.map { e in
            let a = current(e) ?? WakeAlarm(e.order)
            return "\(a.timeText), \(a.repeatText), \(stateText(e))\(a.label.isEmpty ? "" : ", „\(a.label)“")"
        }.joined(separator: "; ") + "."
    }

    func stateText(_ e: RemoteAlarmEntry) -> String {
        if e.order.op == .remove || (e.state == .pending && AlarmStore.shared.alarm(id: e.id)?.enabled != true) { return "wird gelöscht, sobald OSKAR auf dem iPhone offen ist" }
        return e.state == .confirmed ? "auf dem iPhone bestätigt" : "wartet aufs iPhone, bis dahin klingelt der Mac"
    }

    /// Vorbei ist vorbei: abgelaufene einmalige Wecker vergessen.
    private func prune() {
        let old = entries.filter { e in
            // Klingelt weder hier noch drüben mehr
            AlarmStore.shared.alarm(id: e.id)?.enabled != true && !MacAlarms.shared.isPending(e.id) && (e.thereUntil ?? .distantPast) < Date()
        }
        if !old.isEmpty { entries.removeAll { e in old.contains { $0.id == e.id } } }
    }

    /// Nach einer Profil-Übernahme: Die ersetzt die Weckerliste, wartende Aufträge brauchen ihren Wecker am Mac aber weiter.
    func restore(from own: [WakeAlarm]) async {
        for e in entries where e.state == .pending && e.order.op == .set {
            if let a = own.first(where: { $0.id == e.id }), a.enabled, a.nextFire() != nil { await AlarmStore.shared.upsert(a) }
        }
        refresh()
    }

    /// Was beim Entkoppeln zu sagen ist.
    func hasAlarms(on peer: String) -> Bool { entries.contains { $0.peer == peer && $0.maybeThere } }

    // MARK: Übergeben

    /// Beim Start, nach Änderungen an der Kopplung und nach dem Aufwachen: nur suchen, solange etwas wartet.
    func refresh() {
        prune()
        // Kopplung gelöst: Was hier noch klingelt, bleibt ein normaler Wecker des Macs
        let known = Set(Handoff.shared.devices.map(\.id))
        if entries.contains(where: { !known.contains($0.peer) }) { entries.removeAll { !known.contains($0.peer) } }
        let waiting = Set(entries.filter { $0.state == .pending }.map(\.peer))
        guard !waiting.isEmpty, Prefs.devicesOn else {
            watcher?.stop(); watcher = nil
            retry?.cancel(); retry = nil
            return
        }
        guard watcher == nil else { return }
        let w = LinkWatcher(LinkService.link, changed: { Task { @MainActor in PhoneAlarms.shared.appeared() } },
                            failed: { Task { @MainActor in PhoneAlarms.shared.lost() } })
        watcher = w
        w.start()
    }

    private func lost() {
        watcher?.stop(); watcher = nil
        later(30)
    }

    /// Ein Gerät ist aufgetaucht – vielleicht das iPhone.
    private func appeared() {
        guard watcher != nil, !sending else { return }
        Task { await deliverWaiting() }
    }

    /// Abgerissen oder abgelehnt: mit wachsendem Abstand noch einmal.
    private func again(_ first: Double) {
        later(min(first * pow(2, Double(min(failures, 6))), 900))
        failures += 1
    }

    private func later(_ seconds: Double) {
        // Der früheste Wunsch gilt
        let at = Date().addingTimeInterval(seconds)
        if retry != nil, retryAt <= at { return }
        retry?.cancel()
        retryAt = at
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            // Loslassen, sonst bräche ein neuer Termin diesen laufenden Durchgang ab
            self?.retry = nil
            self?.refresh()
            await self?.deliverWaiting()
        }
    }

    private func deliverWaiting() async {
        guard !sending else { return }
        var away: Set<String> = []
        for id in entries.filter({ $0.state == .pending }).map(\.id) {
            guard let before = entries.first(where: { $0.id == id }), before.state == .pending, !away.contains(before.peer) else { continue }
            let time = (current(before) ?? WakeAlarm(before.order)).timeText
            let error = await deliver(id)
            let after = entries.first { $0.id == id }
            if after?.state == .confirmed {
                report?("Der Wecker um \(time) steht jetzt auf deinem iPhone. Der Mac klingelt dafür nicht mehr.")
            } else if after == nil, error == nil, before.order.op == .remove {
                report?("Der Wecker um \(time) ist jetzt auch auf dem iPhone gelöscht.")
            } else if let error {
                // Nicht da: die Suche meldet sich, wenn es auftaucht. Ein anderes gekoppeltes iPhone ist es vielleicht.
                if error as? LinkError == .notFound { away.insert(before.peer); continue }
                // Einer abgelehnt: Die anderen können trotzdem klappen. Abgerissen: in Ruhe noch einmal.
                if case .refused = error as? LinkError { again(300); continue }
                away.insert(before.peer)
                again(20)
            }
        }
        refresh()
    }

    /// Alles Wartende für dieses iPhone jetzt übergeben (OSKAR ist dort schon offen).
    func syncNow(_ peer: String) async -> (done: Int, left: Int, note: String) {
        func waiting() -> [RemoteAlarmEntry] { entries.filter { $0.state == .pending && $0.peer == peer } }
        for _ in 0..<40 where sending { try? await Task.sleep(for: .milliseconds(250)) }
        prune()
        let before = Set(waiting().map(\.id))
        guard !before.isEmpty else { return (0, 0, "") }
        await deliverWaiting()
        let left = waiting()
        return (before.subtracting(left.map(\.id)).count, left.count, left.first?.note ?? "")
    }

    /// Gleich beim Befehl. Liefert den Grund, falls es nicht klappt.
    private func deliverNow(_ id: UUID) async -> String {
        defer { refresh() }
        for _ in 0..<40 where sending { try? await Task.sleep(for: .milliseconds(250)) }
        guard Prefs.devicesOn else { return "Die Verbindung zum iPhone ist in den Einstellungen unter Geräte ausgeschaltet." }
        guard let error = await deliver(id, wake: true) else {
            let due = AlarmStore.shared.alarm(id: id)?.nextFire()
            return due.map { $0.timeIntervalSinceNow <= RemoteAlarmStep.margin } ?? true ? "Es klingelt gleich, das reicht für die Übergabe nicht mehr."
                : "Er hat sich gerade noch geändert, ich übertrage den neuen Stand gleich."
        }
        if case .refused = error as? LinkError { again(300) } else if error as? LinkError != .notFound { again(20) }
        return error as? LinkError == .notFound ? "\(Handoff.shared.wakeProblem ?? "Ich erreiche es nicht.") Öffne dort OSKAR im selben WLAN, dann \(entries.first { $0.id == id }?.order.op == .remove ? "lösche ich ihn dort" : "übertrage ich den Wecker") von selbst."
            : (error as? LinkError ?? .closed).localizedDescription
    }

    /// Einen Auftrag übergeben. nil = nichts schiefgegangen (übergeben, erledigt oder noch nicht dran).
    private func deliver(_ id: UUID, wake: Bool = false) async -> Error? {
        guard !sending else { return LinkError.timeout }
        sending = true
        defer { sending = false }
        guard let e = entries.first(where: { $0.id == id }) else { return nil }
        let mirror = AlarmStore.shared.alarm(id: id).flatMap { $0.enabled ? $0 : nil }, due = mirror?.nextFire()
        switch RemoteAlarmStep.next(e, mirror: mirror?.remote(revision: 1), due: due, ringing: MacAlarms.shared.isPending(id), now: Date()) {
        case .wait:
            if e.state == .pending { later(60) }
            return nil
        case .drop: entries.removeAll { $0.id == id }; return nil
        case .send(let order):
            do {
                try await Handoff.shared.deliver(order, to: e.peer, wake: wake) {
                    // Ab hier kann der Auftrag drüben sein, auch wenn die Bestätigung verloren geht. Beim Entfernen bleiben
                    // die Zeiten für die Anzeige stehen.
                    // Inzwischen geändert oder gelöscht: gar nicht erst schicken, der neuere Auftrag wartet schon.
                    guard self.entries.contains(where: { $0.id == id && $0.order.id == e.order.id }) else { throw LinkError.cancelled }
                    self.update(id, ifOrder: e.order.id) { x in
                        if order.op == .set {
                            x.thereUntil = max(x.thereUntil ?? .distantPast, order.days.isEmpty ? due ?? .distantFuture : .distantFuture)
                        }
                        if order.op == .set { x.order = order } else { x.order.op = .remove; x.order.id = order.id; x.order.revision = order.revision }
                    }
                }
            } catch {
                update(id, ifOrder: order.id) { x in
                    x.note = (error as? LinkError ?? .closed).localizedDescription
                    // Ausdrücklich abgelehnt heißt: Drüben hat sich nichts geändert
                    if case .refused = error as? LinkError { x.thereUntil = e.thereUntil }
                }
                return error
            }
            failures = 0
            // Inzwischen geändert oder gelöscht? Dann gilt der neuere Auftrag, er wartet schon.
            guard entries.contains(where: { $0.id == id && $0.order.id == order.id }) else { return nil }
            if order.op == .remove { entries.removeAll { $0.id == id }; return nil }
            // Am Mac inzwischen verstellt oder gelöscht? Dann noch nicht bestätigt, der nächste Durchgang schickt den neuen Stand.
            guard let now = AlarmStore.shared.alarm(id: id), now.enabled, now.remote(revision: 1).sameContent(as: order) else { later(1); return nil }
            // Klingelt er hier gerade schon, soll er das zu Ende tun
            guard !MacAlarms.shared.isPending(id) else { later(60); return nil }
            update(id, ifOrder: order.id) { $0.state = .confirmed; $0.note = ""; $0.confirmed = order; $0.thereUntil = order.days.isEmpty ? due : .distantFuture }
            AlarmStore.shared.delete(id)
            return nil
        }
    }

    private func update(_ id: UUID, ifOrder order: UUID, _ change: (inout RemoteAlarmEntry) -> Void) {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.order.id == order }) else { return }
        var e = entries[i]; change(&e); entries[i] = e
    }
}

/// Meldet, wenn im lokalen Netz ein Dienst auftaucht. Läuft nur, solange ein Auftrag wartet.
final class LinkWatcher: @unchecked Sendable {
    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "de.oskar.watcher")

    init(_ service: String, changed: @escaping @Sendable () -> Void, failed: @escaping @Sendable () -> Void) {
        let p = NWParameters()
        LinkTLS.restrict(p, loopback: false)
        browser = NWBrowser(for: .bonjour(type: service, domain: "local."), using: p)
        browser.browseResultsChangedHandler = { results, changes in
            guard changes.contains(where: { if case .added = $0 { return true } else { return false } }) else { return }
            changed()
        }
        browser.stateUpdateHandler = { if case .failed = $0 { failed() } }
    }

    func start() { browser.start(queue: queue) }
    func stop() { browser.stateUpdateHandler = nil; browser.browseResultsChangedHandler = nil; browser.cancel() }
}
#endif

// MARK: - Empfänger

/// Aufträge vom gekoppelten Mac annehmen. Sie laufen nicht durchs Modell und können nur Wecker betreffen, die derselbe
/// Mac hier gestellt hat – die eigenen Wecker des Nutzers sind tabu.
@MainActor
enum AlarmInbox {
    private static let key = "_devices.alarmOrigins"
    private static var known: [String: RemoteAlarmRule.Known] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: RemoteAlarmRule.Known].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
    /// Aufträge kommen in getrennten Verbindungen an – streng nacheinander abarbeiten.
    private static var busy = false

    /// nil = ausgeführt (erst dann wird bestätigt), sonst der Grund.
    static func accept(_ o: RemoteAlarm, from peer: String) async -> LinkRefusal? {
        #if os(iOS) && canImport(AlarmKit)
        guard Prefs.devicesAlarms else { return .alarmsOff }
        guard #available(iOS 26.0, *) else { return .tooOld }
        guard !busy else { return .busy }
        busy = true
        defer { busy = false }
        let id = o.alarmID.uuidString, store = AlarmStore.shared
        switch RemoteAlarmRule.judge(o, from: peer, known: known[id], existsLocally: store.alarm(id: o.alarmID) != nil) {
        // Hat der Nutzer ihn hier inzwischen gelöscht, darf der Mac nicht verstummen, als stünde er
        case .alreadyDone: return o.op == .remove || store.alarm(id: o.alarmID)?.enabled == true ? nil : .removedThere
        case .stale, .forbidden: return .notAllowed
        case .apply: break
        }
        if o.op == .remove {
            // Vormerken bleibt: Ein verspäteter älterer Auftrag soll ihn nicht wiederbeleben
            store.delete(o.alarmID)
            known[id] = .init(peer: peer, revision: o.revision, orderID: o.id, removed: true)
            Handoff.shared.note("Vom Mac gelöscht: Wecker \(removedTime(o)).")
            tidy()
            return nil
        }
        let a = WakeAlarm(o)
        guard a.nextFire() != nil else { return .past }
        // Erlaubnis zuerst: Ein abgelehnter neuer Stand soll den alten Wecker nicht mitreißen
        do { try await MorningAlarmScheduler.authorize() } catch { return .noPermission }
        // Vorher als Wecker dieses Macs vormerken: Bricht es danach ab, gälte er sonst als eigener Wecker des Nutzers und bliebe unerreichbar
        let old = store.alarm(id: a.id)
        if known[id] == nil { known[id] = .init(peer: peer, revision: o.revision - 1, orderID: UUID()) }
        await store.upsert(a)
        guard store.alarm(id: a.id)?.enabled == true else {
            if let old { await store.upsert(old) } else { store.delete(a.id) }
            return .failed
        }
        known[id] = .init(peer: peer, revision: o.revision, orderID: o.id)
        Handoff.shared.note("Vom Mac gestellt: Wecker \(a.timeText), \(a.repeatText).")
        tidy()
        return nil
        #else
        return .notAllowed
        #endif
    }

    private static func removedTime(_ o: RemoteAlarm) -> String { String(format: "%02d:%02d", o.hour, o.minute) }

    private static func tidy() {
        guard known.count > 200 else { return }
        let alive = Set(AlarmStore.shared.alarms.map(\.id.uuidString))
        known = known.filter { alive.contains($0.key) }
    }
}
