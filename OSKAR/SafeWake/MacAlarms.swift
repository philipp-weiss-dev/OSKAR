#if os(macOS)
import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import UserNotifications

extension Prefs {
    /// Mac nicht einschlafen lassen, wenn bald ein Wecker klingelt.
    static var alarmKeepsAwake: Bool { UserDefaults.standard.object(forKey: "alarmKeepsAwake") as? Bool ?? true }
}

/// Wecker und Timer auf dem Mac. AlarmKit gibt es hier nicht, also klingelt OSKAR selbst: eine genaue Uhr für den nächsten
/// Termin, ein Fenster, ein Ton. Schläft der Mac oder ist OSKAR zu, wird Verpasstes beim nächsten Mal bemerkt;
/// als Ersatz stehen Mitteilungen bereit (`MacAlarmNotices`).
///
/// Was wann passiert, entscheiden `AlarmPlan` und `RingLogic`; hier wird es nur ausgeführt.
@MainActor
@Observable
final class MacAlarms {
    static let shared = MacAlarms()

    private(set) var sessions: [RingSession] = []
    var ringing: [RingSession] { sessions.filter(\.isRinging) }
    var isRinging: Bool { sessions.contains(where: \.isRinging) }
    /// Nachwecker oder Schlummern steht noch aus (oder ein Nachwecker klingelt).
    var hasPending: Bool { sessions.contains { !$0.isRinging || $0.kind == .followUp } }

    // Verbindung zur App
    @ObservationIgnored private var isListening: () -> Bool = { false }
    @ObservationIgnored private var report: (String) -> Void = { _ in }
    @ObservationIgnored private var startBriefing: () -> Void = {}

    @ObservationIgnored private var started = false
    @ObservationIgnored private var launchedAt = Date()
    @ObservationIgnored private var clock: DispatchSourceTimer?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// Welcher Nachwecker beobachtet wird und seit wann.
    @ObservationIgnored private var watched: (id: UUID, from: Date?)?
    /// Zwischen Einschlafen und echtem Aufwachen – dazwischen kann der Mac kurz im Dunkeln laufen (Power Nap).
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var panel: MacAlarmPanel?
    @ObservationIgnored private let audio = MacRingAudio()
    @ObservationIgnored private var ducked = false
    @ObservationIgnored private var activity: (token: NSObjectProtocol, awake: Bool)?
    @ObservationIgnored private var lastOnMains: Bool?

    // Führender Unterstrich: gehört zu genau diesem Mac und geht nicht mit dem Profil auf Reisen (`ProfileTransfer`)
    private static let checkedKey = "_macAlarms.checkedUntil"
    private static let sessionsKey = "_macAlarms.sessions"
    private static let zoneKey = "_macAlarms.zone"
    private static let adoptedKey = "_macAlarms.adopted"
    private static let adoptedCountKey = "_macAlarms.adoptedCount"

    /// Wie viele vom iPhone mitgebrachte Wecker ausgeschaltet wurden (für den Hinweis in der Weckerliste).
    var adoptedCount = UserDefaults.standard.integer(forKey: "_macAlarms.adoptedCount") {
        didSet { UserDefaults.standard.set(adoptedCount, forKey: Self.adoptedCountKey) }
    }

    // MARK: Start

    func start(isListening: @escaping () -> Bool, report: @escaping (String) -> Void, startBriefing: @escaping () -> Void) {
        guard !started else { return }
        started = true
        launchedAt = Date()
        self.isListening = isListening
        self.report = report
        self.startBriefing = startBriefing
        audio.recover()
        MacAlarmNotices.clearLocked()   // von einem Absturz übrig
        let d = UserDefaults.standard
        // Bisher standen Wecker auf dem Mac nur in der Liste. Sie sollen nicht plötzlich alle losgehen.
        if !d.bool(forKey: Self.adoptedKey) {
            adoptedCount = AlarmStore.shared.switchOffForeign()
            d.set(true, forKey: Self.adoptedKey)
        }
        loadSessions()
        adjustZone()
        observe()
        evaluate()
    }

    private func observe() {
        let ws = NSWorkspace.shared.notificationCenter, nc = NotificationCenter.default
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                MacAlarms.shared.asleep = false
                MacAlarms.shared.evaluate()
            }
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacAlarms.shared.willSleep() }
        }
        nc.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacAlarms.shared.evaluate() }
        }
        nc.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                MacAlarms.shared.adjustZone()
                MacAlarms.shared.evaluate()
                MacAlarms.shared.refreshNotices()
            }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacAlarms.shared.panel?.place() }
        }
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacAlarms.shared.quit() }
        }
        // Netzteil gezogen oder eingesteckt
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in MacAlarms.shared.powerChanged() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    private func adjustZone() {
        NSTimeZone.resetSystemTimeZone()
        let d = UserDefaults.standard, now = TimeZone.current
        if let id = d.string(forKey: Self.zoneKey), id != now.identifier, let old = TimeZone(identifier: id) {
            AlarmStore.shared.move(from: old, to: now)
        }
        d.set(now.identifier, forKey: Self.zoneKey)
    }

    // MARK: Änderungen an der Weckerliste

    /// Vor einer Änderung: Alles bis jetzt Fällige noch nach dem alten Stand behandeln.
    func settle() { if started { evaluate() } }

    /// Nach einer Änderung. Neue Zeiten oder ausgeschaltet → was davon klingelt oder schlummert, ist hinfällig.
    /// Nachwecker bleiben wie auf dem iPhone unabhängig davon.
    func changed(_ id: UUID, scheduleChanged: Bool) {
        guard started else { return }
        if scheduleChanged {
            sessions.removeAll { $0.alarm == id && $0.kind != .followUp }
        } else if let a = AlarmStore.shared.alarm(id: id) {
            for i in sessions.indices where sessions[i].alarm == id && sessions[i].kind != .followUp {
                sessions[i].label = ringLabel(a)
                sessions[i].briefing = a.briefing
                sessions[i].safeWake = a.safeWake
            }
        }
        evaluate()
        refreshNotices()
    }

    /// Die ganze Liste wurde ersetzt (Profil-Import).
    func reloaded() {
        guard started else { return }
        let known = Set(AlarmStore.shared.alarms.filter(\.enabled).map(\.id))
        sessions.removeAll { $0.kind != .followUp && !known.contains($0.alarm) }
        // Importierte Zeiten von früher sind nichts Verpasstes
        UserDefaults.standard.set(Date(), forKey: Self.checkedKey)
        evaluate()
        refreshNotices()
    }

    func isPending(_ id: UUID) -> Bool { sessions.contains { $0.alarm == id && $0.kind != .followUp } }

    // MARK: Prüfen und Uhr stellen

    func evaluate() {
        guard started else { return }
        let now = Date(), store = AlarmStore.shared, d = UserDefaults.standard
        let since = AlarmPlan.since(stored: d.object(forKey: Self.checkedKey) as? Date, now: now)
        let plan = AlarmPlan.check(store.alarms, since: since, now: now)
        // Nur kurz im Dunkeln wach: Niemand hört etwas. Nichts abhaken – das echte Aufwachen entscheidet, ob es noch klingelt.
        if asleep, PowerRoot.darkWake {
            // Ist der Mac offen, weckt ihn das ganz auf; zugeklappt bliebe es wirkungslos
            if !PowerRoot.lidClosed, !plan.ring.isEmpty || sessions.contains(where: { !$0.isRinging && $0.ringAt <= now }) { audio.wakeDisplay() }
            return setClock(now.addingTimeInterval(30))
        }
        var reports: [String] = []
        for h in plan.missed {
            guard let a = store.alarm(id: h.alarm) else { continue }
            reports.append(AlarmWords.missed(label: ringLabel(a), timer: a.isTimer, at: h.at, count: h.count, running: h.at >= launchedAt, now: now))
        }
        for h in plan.ring {
            guard let a = store.alarm(id: h.alarm) else { continue }
            sessions.removeAll { $0.alarm == a.id && $0.kind != .followUp }
            sessions.append(RingSession(alarm: a.id, kind: isPlainTimer(a) ? .timer : .alarm, label: ringLabel(a),
                                        briefing: a.briefing, safeWake: a.safeWake, due: h.at, ringAt: h.at))
        }
        let step = RingLogic.advance(sessions, now: now, holdFollowUps: SafeWakeRunner.running)
        sessions = step.sessions
        // Erst sichern, dann melden: Was hier abgearbeitet ist, kommt auch nach einem Absturz nicht noch einmal
        d.set(max(now, since), forKey: Self.checkedKey)
        saveSessions()
        let pending = Set(sessions.filter { $0.kind != .followUp }.map(\.alarm))
        store.retire(Set(plan.missed.map(\.alarm) + plan.stale + step.ended.filter { $0.kind != .followUp }.map(\.alarm)).subtracting(pending))

        for s in step.missed {
            if s.isRinging {
                reports.append("\(name(s)) hat nicht zu Ende geklingelt – wahrscheinlich hat der Mac geschlafen.")
                continue
            }
            reports.append("\(name(s)) sollte nach dem Schlummern noch einmal klingeln, aber \(s.ringAt >= launchedAt ? "der Mac hat geschlafen" : "OSKAR war nicht geöffnet").")
        }
        for s in step.gaveUp { reports.append("\(name(s)) hat mehrmals geklingelt, ohne dass jemand reagiert hat. Ich habe ihn ausgemacht.") }
        for s in step.dropped where s.kind == .followUp { SafeWakeLog.add("Nachwecker entfällt – der Mac war zwischendurch zu") }
        for s in step.snoozed { SafeWakeLog.add("\(name(s)): keine Reaktion, schlummert von selbst (\(s.autoSnoozes). Mal)") }
        for s in step.started { SafeWakeLog.add("\(name(s)) klingelt") }

        if !step.started.isEmpty || !step.snoozed.isEmpty || !step.ended.isEmpty || !plan.missed.isEmpty { refreshNotices() }
        updateRinging(new: !step.started.isEmpty)
        updateWatch()
        arm(next: AlarmPlan.earlier(plan.next, RingLogic.nextRing(sessions)), now: now)
        if !reports.isEmpty {
            let text = reports.joined(separator: "\n")
            report(text)
            MacAlarmNotices.tell(text)
        }
    }

    private func isPlainTimer(_ a: WakeAlarm) -> Bool { a.isTimer && !a.briefing && a.wakeUp != true }

    /// „Wecker in 30 Minuten“ heißt in der Liste „Timer 30 Min.“, klingeln soll er wie ein Wecker.
    private func ringLabel(_ a: WakeAlarm) -> String { a.isTimer && a.wakeUp == true ? "" : a.label }

    private func name(_ s: RingSession) -> String {
        if s.kind == .followUp { return "Der Nachwecker" }
        return s.label.isEmpty ? "Der Wecker um \(Self.hm(s.due))" : s.kind == .timer ? "„\(s.label)“" : "Der Wecker „\(s.label)“"
    }

    private static func hm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func arm(next: Date?, now: Date) {
        clock?.cancel()
        clock = nil
        let mains = NightAwake.onMains
        lastOnMains = mains
        holdAwake(next: next, now: now, onMains: mains)
        // Auch dann aufwachen, wenn der Mac ab jetzt wach gehalten werden muss
        let boundary = [AlarmPower.boundary(due: next, now: now, onMains: mains, enabled: Prefs.alarmKeepsAwake),
                        AlarmPower.boundary(due: next, now: now, onMains: true, enabled: true)].compactMap { $0 }.min()
        if let at = AlarmPlan.earlier(next, boundary) { setClock(at) }
    }

    private func setClock(_ at: Date) {
        clock?.cancel()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.schedule(wallDeadline: .now() + max(0.01, at.timeIntervalSinceNow), leeway: .milliseconds(1))
        t.setEventHandler { MainActor.assumeIsolated { MacAlarms.shared.evaluate() } }
        t.resume()
        clock = t
    }

    // MARK: Wach bleiben

    /// Ab einem Tag vorher nicht ausbremsen lassen (App Nap) und – je nach Strom und Einstellung – den Ruhezustand
    /// verhindern. Der Bildschirm darf ausgehen. Endet OSKAR, gibt macOS die Sperre von selbst frei.
    private func holdAwake(next: Date?, now: Date, onMains: Bool) {
        let soon = isRinging || next.map { $0.timeIntervalSince(now) <= AlarmPower.onMainsAhead } ?? false
        let awake = isRinging || AlarmPower.keepsAwake(due: next, now: now, onMains: onMains, enabled: Prefs.alarmKeepsAwake)
        if soon, let a = activity, a.awake == awake { return }
        let old = activity
        activity = !soon ? nil
            : (ProcessInfo.processInfo.beginActivity(options: awake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep, reason: "OSKAR Wecker"), awake)
        if let old { ProcessInfo.processInfo.endActivity(old.token) }
    }

    private func powerChanged() {
        // Kommt auch bei jedem Prozent Akku
        guard started, NightAwake.onMains != lastOnMains else { return }
        evaluate()
    }

    /// Schalter „Mac wach halten“ umgelegt.
    func awakeSettingChanged() { evaluate() }

    /// Ehrlicher Zusatz zur Bestätigung, wenn dieser Wecker gefährdet ist.
    func riskNote(_ a: WakeAlarm) -> String {
        AlarmPower.riskNote(due: a.nextFire(), now: Date(), onMains: NightAwake.onMains, enabled: Prefs.alarmKeepsAwake).map { " " + $0 } ?? ""
    }

    // MARK: Klingeln

    private func updateRinging(new: Bool) {
        let now = ringing
        guard !now.isEmpty else { return silence() }
        if new {
            // Nicht gleichzeitig reden und klingeln
            if SpeechOutput.shared.isSpeaking || SpeechOutput.shared.isActive { SpeechOutput.shared.stop() }
            audio.wakeDisplay()
            if panel == nil { panel = MacAlarmPanel() }
            panel?.present()
            SwarmSignal.shared.pulse(1)
            tellIfLocked(now)
        }
        if !ducked { ducked = true; MusicDucker.shared.duck() }
        let wake = now.contains { $0.kind != .timer }
        audio.start(.init(sound: Prefs.ringSound((now.map(\.round).max() ?? 0) + 1), builtInSpeaker: wake,
                          quietBelow: wake ? 0.35 : 0.2, volume: wake ? 0.5 : 0.35,
                          fadeIn: now.contains { $0.kind == .alarm } ? 15 : 2))
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var tick = 0
            var quietSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                tick += 1
                // Leiser, solange OSKAR zuhört oder antwortet – aber nicht endlos, sonst verschläft man in einem offenen Gespräch
                let busy = self.isListening() || SpeechOutput.shared.isSpeaking
                quietSince = busy ? quietSince ?? Date() : nil
                self.audio.setQuiet(quietSince.map { Date().timeIntervalSince($0) < 45 } ?? false)
                if tick % 8 == 0 { self.audio.check() }
                if tick % 80 == 0 { self.audio.wakeDisplay() }
                if tick % 4 == 0, self.ringing.contains(where: { Date().timeIntervalSince($0.ringingSince ?? Date()) >= RingLogic.ringFor }) {
                    self.evaluate()
                }
            }
        }
    }

    /// Über dem Sperrbildschirm ist das Fenster nicht zu sehen – dort sagt eine stille Mitteilung, wie man es stoppt.
    private func tellIfLocked(_ now: [RingSession]) {
        guard let s = now.first else { return }
        let what = s.kind == .timer ? "Timer" : s.kind == .followUp ? "Nachwecker" : "Wecker \(Self.hm(s.due))"
        Task { [weak self] in
            // Fragt den Fensterserver, deshalb nicht auf dem Hauptthread
            let locked = await Task.detached {
                CGSessionCopyCurrentDictionary().flatMap { ($0 as NSDictionary)["CGSSessionScreenIsLocked"] as? Bool } == true
            }.value
            guard locked, let self, self.isRinging else { return }
            MacAlarmNotices.tellLocked("\(what) klingelt – zum Stoppen den Mac entsperren.")
        }
    }

    private func silence() {
        guard loop != nil else { return }
        MacAlarmNotices.clearLocked()
        loop?.cancel()
        loop = nil
        audio.stop()
        if let p = panel {
            p.orderOut(nil)
            // Erst nach dem laufenden Klick freigeben – der kam gerade aus diesem Fenster
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = p }
        }
        panel = nil
        if ducked { ducked = false; MusicDucker.shared.release() }
    }

    /// Stopp (Knopf oder Zuruf). Startet das Briefing, wenn einer der Wecker eines hat; liefert, ob es das tut.
    /// `wishes` gilt nur für dieses Mal, die Einstellungen des Weckers bleiben.
    @discardableResult
    func stop(_ wishes: RingCommand.Wishes = .init()) -> Bool {
        var r = RingLogic.stop(sessions, now: Date(), safeWakeMinutes: Prefs.safeWakeMinutes)
        guard !r.stopped.isEmpty else { return false }
        if !wishes.check { r.sessions.removeAll { $0.kind == .followUp } }
        end(r.stopped, rest: r.sessions)
        if let f = r.sessions.first(where: { $0.kind == .followUp && $0.watchFrom != nil && !$0.isRinging }) {
            SafeWakeLog.add("Kontrolle Runde \(f.round), Nachwecker um \(Self.hm(f.ringAt)), wenn Tastatur und Maus still bleiben")
        }
        let briefing = wishes.briefing ?? r.stopped.contains(where: \.briefing)
        if briefing { startBriefing() }
        return briefing
    }

    func snooze(minutes: Int = RingLogic.snoozeMinutes) {
        guard isRinging else { return }
        sessions = RingLogic.snooze(sessions, now: Date(), minutes: minutes)
        evaluate()
        refreshNotices()
    }

    /// Alles beenden: Klingeln, Schlummern und Nachwecker – ohne neue Kontrolle und ohne Briefing.
    func stopAll() -> String {
        guard !sessions.isEmpty else { return "Es sind gerade keine Nachwecker aktiv." }
        let all = sessions
        end(all, rest: [])
        SafeWakeLog.add("Nachwecker manuell gestoppt")
        if all.contains(where: { $0.kind == .followUp }) { return "Alle Nachwecker sind gestoppt." }
        return all.contains(where: \.isRinging) ? "Okay, der Wecker ist aus." : "Okay, es klingelt nicht noch einmal."
    }

    private func end(_ done: [RingSession], rest: [RingSession]) {
        sessions = rest
        AlarmStore.shared.retire(Set(done.filter { $0.kind != .followUp }.map(\.alarm)))
        evaluate()
        refreshNotices()
    }

    /// Zuruf, während es klingelt. nil = nicht gemeint (oder es klingelt nichts).
    func handle(_ text: String) -> (reply: String, briefing: Bool)? {
        guard isRinging, let cmd = RingCommand.match(text, names: Self.names) else { return nil }
        let english = Prefs.language.hasPrefix("en") || RingCommand.isEnglish(text)
        switch cmd {
        case .stop:
            let wishes = RingCommand.wishes(text, names: Self.names)
            let briefing = stop(wishes)
            let checks = sessions.contains { $0.kind == .followUp }
            if checks, !briefing {
                return (english ? "Okay. I'll ring again unless you use the keyboard or mouse." : "Okay. Ich klingle gleich noch mal, wenn du nicht an Tastatur oder Maus gehst.", false)
            }
            // Die Musik selbst fasst der Stopp nicht an – dann auch nicht so klingen
            if wishes.music { return (english ? "Okay, the ringing is off." : "Okay, das Klingeln ist aus.", briefing) }
            return (english ? "Okay, it's off." : "Okay, ist aus.", briefing)
        case .snooze(let m):
            snooze(minutes: m)
            return (english ? "Okay, again in \(m == 1 ? "a minute" : "\(m) minutes")." : "Okay, in \(m == 1 ? "einer Minute" : "\(m) Minuten") wieder.", false)
        }
    }

    /// Würde `handle` diesen Satz übernehmen?
    func wants(_ text: String) -> Bool { isRinging && RingCommand.match(text, names: Self.names) != nil }

    private static var names: [String] { Personas.all.flatMap { [$0.name, $0.spokenName] } }

    /// Solange es klingelt, schaltet kein Satz ohne Uhrzeit den Wecker, sein Briefing oder SafeWake für immer aus
    /// („Mach den Wecker nicht aus“).
    func forbids(_ action: String, time: String?) -> Bool {
        isRinging && time == nil && ["disable", "briefing_off", "safewake_off"].contains(action)
    }

    /// Deckel zu, während es klingelt: Da hat jemand reagiert. Nach einem Aufwachen im Dunkeln heißt es nichts.
    private func willSleep() {
        // Erst danach gilt der Mac als schlafend, `end` prüft noch einmal alles
        defer { asleep = true }
        let r = ringing
        guard !asleep, !r.isEmpty else { return }
        SafeWakeLog.add("Mac zugeklappt – Klingeln beendet")
        end(r, rest: sessions.filter { !$0.isRinging })
    }

    /// OSKAR wird beendet, während es klingelt: Das zählt als Stopp. Schlummern übernimmt die Ersatz-Mitteilung.
    private func quit() {
        let r = ringing
        if !r.isEmpty {
            sessions.removeAll(where: \.isRinging)
            AlarmStore.shared.retire(Set(r.filter { $0.kind != .followUp }.map(\.alarm)))
            saveSessions()
        }
        panel?.orderOut(nil)
        MacAlarmNotices.clearLocked()
        audio.stopNow()
    }

    // MARK: SafeWake

    /// Solange ein Nachwecker aussteht, auf echte Eingaben achten. Kommen genug, ist er abgesagt.
    private func updateWatch() {
        guard let f = sessions.first(where: { $0.kind == .followUp && $0.watchFrom != nil && !$0.isRinging }) else {
            watch?.cancel()
            watch = nil
            return
        }
        // Ein neuer Nachwecker hat den alten ersetzt: Eingaben von vorher zählen für ihn nicht
        if watch != nil, let w = watched, w == (f.id, f.watchFrom) { return }
        watch?.cancel()
        watched = (f.id, f.watchFrom)
        watch = Task { [weak self] in
            var proof = AwakeProof(from: f.watchFrom ?? Date())
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
                let input = Date().addingTimeInterval(-idle)
                // OSKARs eigene Klicks und Tasten sind kein Lebenszeichen
                if let own = SyntheticInput.lastPosted, input > own.addingTimeInterval(-0.5), input < own.addingTimeInterval(1) { continue }
                guard proof.note(input: input) else { continue }
                self.watch = nil
                self.sessions.removeAll { $0.id == f.id }
                SafeWakeLog.add("Aufgestanden erkannt: Tastatur oder Maus benutzt")
                SwarmSignal.shared.feel(.freude, hold: 6)
                self.evaluate()
                self.refreshNotices()
                return
            }
        }
    }

    // MARK: Sichern

    private func saveSessions() {
        if sessions.isEmpty { UserDefaults.standard.removeObject(forKey: Self.sessionsKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(sessions), forKey: Self.sessionsKey) }
    }

    /// Nach einem Absturz weiterklingeln, wenn es noch nicht zu lange her ist.
    private func loadSessions() {
        guard let data = UserDefaults.standard.data(forKey: Self.sessionsKey),
              let list = try? JSONDecoder().decode([RingSession].self, from: data) else { return }
        sessions = list.compactMap { s in
            guard s.isRinging else { return s }
            guard Date().timeIntervalSince(s.ringAt) <= AlarmPlan.grace else { return nil }
            var s = s
            s.ringingSince = nil
            return s
        }
    }

    // MARK: Mitteilungen

    /// Erst wenn der Nutzer selbst einen Wecker stellt, nach der Erlaubnis fragen.
    func askForNotices() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            if ok { Task { @MainActor in MacAlarms.shared.refreshNotices() } }
        }
    }

    func refreshNotices() {
        guard started else { return }
        MacAlarmNotices.schedule(alarms: AlarmStore.shared.alarms, sessions: sessions)
    }
}

/// Was der Kern von macOS über den Schlafzustand weiß.
private enum PowerRoot {
    /// Läuft der Mac nur im Dunkeln (Power Nap, Wartung), ohne Bildschirm? Unbekannt zählt als wach – lieber klingeln.
    static var darkWake: Bool {
        guard let bits = read("System Capabilities") as? Int else { return false }
        return bits & Int(kIOPMSystemCapabilityGraphics) == 0
    }

    static var lidClosed: Bool { read("AppleClamshellState") as? Bool ?? false }

    private static func read(_ key: String) -> Any? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// Ersatz, falls OSKAR nicht läuft, wenn ein Wecker fällig ist: Mitteilungen mit Ton, ein paar Sekunden nach der Zeit.
/// Klingelt OSKAR selbst, nimmt er sie vorher weg.
@MainActor
enum MacAlarmNotices {
    private static let prefix = "wecker-"
    private static let delay: TimeInterval = 5
    private static var task: Task<Void, Never>?

    static func schedule(alarms: [WakeAlarm], sessions: [RingSession]) {
        let now = Date()
        var requests = AlarmPlan.backups(alarms, now: now).compactMap { b in
            alarms.first { $0.id == b.alarm }.map { a in request(a.id, a.label, b.at, exact: a.exact != nil) }
        }
        for s in sessions where s.kind != .followUp && !s.isRinging && s.ringAt > now {
            requests.append(request(s.alarm, s.label, s.ringAt, exact: true))
        }
        let previous = task
        previous?.cancel()
        task = Task {
            // Nacheinander, damit ein älterer Stand nicht den neueren überschreibt
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: old)
            let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            center.removeDeliveredNotifications(withIdentifiers: shown)
            guard !Task.isCancelled, !requests.isEmpty,
                  await center.notificationSettings().authorizationStatus == .authorized else { return }
            for r in requests {
                if Task.isCancelled { return }
                try? await center.add(r)
            }
        }
    }

    private static func request(_ id: UUID, _ label: String, _ at: Date, exact: Bool) -> UNNotificationRequest {
        let c = UNMutableNotificationContent()
        let time = Calendar.current.dateComponents([.hour, .minute], from: at)
        c.title = label.isEmpty ? "Wecker" : label
        c.body = String(format: "Es ist %02d:%02d Uhr. OSKAR ist nicht geöffnet und kann nicht selbst klingeln.", time.hour ?? 0, time.minute ?? 0)
        c.sound = Prefs.ringSound(1).file.map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
        c.interruptionLevel = .timeSensitive
        let when = at.addingTimeInterval(delay)
        // Uhrzeiten wandern bei einem Wechsel der Zeitzone mit, Timer nicht
        let trigger: UNNotificationTrigger = exact
            ? UNTimeIntervalNotificationTrigger(timeInterval: max(1, when.timeIntervalSinceNow), repeats: false)
            : UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: when), repeats: false)
        return UNNotificationRequest(identifier: "\(prefix)\(id.uuidString)-\(Int(at.timeIntervalSince1970))", content: c, trigger: trigger)
    }

    private static let lockedID = "klingelt-gesperrt"

    /// Es klingelt, aber der Mac ist gesperrt. Ohne Ton – der Wecker ist zu hören.
    static func tellLocked(_ text: String) {
        let c = UNMutableNotificationContent()
        c.title = "Wecker"
        c.body = text
        c.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: lockedID, content: c, trigger: nil)) { _ in }
    }

    static func clearLocked() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [lockedID])
    }

    /// Einmalige Nachricht (verpasst, ohne Reaktion) – ohne Ton, der Satz steht auch im Chat.
    static func tell(_ text: String) {
        let c = UNMutableNotificationContent()
        c.title = "Wecker"
        c.body = text
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = SituationBanner.shared }
        center.add(UNNotificationRequest(identifier: "weckerbericht-\(Date().timeIntervalSince1970)", content: c, trigger: nil)) { _ in }
    }
}
#endif
