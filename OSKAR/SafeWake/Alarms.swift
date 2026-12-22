import Foundation
import Observation
#if canImport(AVFoundation)
import AVFoundation
#endif

// MARK: - Wecktöne

/// Wecktöne. Die Dateien liegen in OSKAR/Resources/Sounds (selbst erzeugt mit Tools/make-sounds.py).
enum AlarmSound: String, CaseIterable, Identifiable, Codable {
    case standard, sanft, morgenlicht, puls, klassisch, dringend
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: "Systemton"
        case .sanft: "Sanfter Morgen"
        case .morgenlicht: "Morgenlicht"
        case .puls: "Puls"
        case .klassisch: "Klassisch"
        case .dringend: "Dringend"
        }
    }
    var file: String? { self == .standard ? nil : "\(rawValue).caf" }

    #if os(macOS)
    /// Tondatei zum Abspielen. „Systemton“ ist auf dem Mac der Weckton von macOS (sonst ein Hinweiston).
    var url: URL? {
        if let file, let u = Bundle.main.url(forResource: file, withExtension: nil) { return u }
        let tones = "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones/"
        return [tones + "Alarm.m4r", tones + "Radar.m4r", "/System/Library/Sounds/Glass.aiff"]
            .first { FileManager.default.isReadableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
    #endif
}

extension Prefs {
    /// Ton für das n-te Klingeln (1 = Wecker, 2 = erster Nachwecker, 3+ = alle weiteren).
    static func ringSound(_ ring: Int) -> AlarmSound {
        let i = min(max(ring, 1), 3)
        let fallback: AlarmSound = i == 1 ? .sanft : i == 2 ? .klassisch : .dringend
        return UserDefaults.standard.string(forKey: "ringSound\(i)").flatMap(AlarmSound.init) ?? fallback
    }
}

#if canImport(AVFoundation)
/// Hörprobe in den Einstellungen.
@MainActor
enum SoundPreview {
    private static var player: AVAudioPlayer?
    static func play(_ s: AlarmSound) {
        player?.stop()
        #if os(macOS)
        guard let url = s.url else { return }
        #else
        guard let file = s.file, let url = Bundle.main.url(forResource: file, withExtension: nil) else {
            AudioServicesPlaySystemSound(1005)
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        // Nur anspielen
        Task { try? await Task.sleep(for: .seconds(5)); player?.setVolume(0, fadeDuration: 0.8) }
    }
    static func stop() { player?.stop() }
}
#endif

// MARK: - Wecker

struct WakeAlarm: Codable, Identifiable, Equatable {
    var id = UUID()
    var hour = 7
    var minute = 0
    /// Wochentage 1 = Montag … 7 = Sonntag. Leer = einmalig.
    var days: [Int] = [1, 2, 3, 4, 5]
    /// Nur bei einmaligen Weckern: an welchem Tag.
    var date: Date?
    var label = ""
    var enabled = true
    var safeWake = false
    /// Beim Beenden Morning Briefing mit Musik starten. Neue Wecker standardmäßig ohne.
    var briefing = false
    /// Nur Timer auf dem Mac: sekundengenaues Ende. Gilt statt Uhrzeit und Datum, bis der Nutzer die Zeit ändert.
    var exact: Date?
    /// Nur auf dem Mac: „Wecker in 30 Minuten“ – technisch ein Timer, soll aber wecken.
    var wakeUp: Bool?

    /// Mit „Timer auf 8 Minuten“ gestellt.
    var isTimer: Bool { isOnce && label.hasPrefix("Timer ") }

    var isOnce: Bool { days.isEmpty }

    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    static let dayNames = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]

    var repeatText: String {
        if isOnce {
            guard let next = nextFire() else { return "Einmalig" }
            let f = DateFormatter()
            f.locale = Locale(identifier: "de_DE")
            if Calendar.current.isDateInToday(next) { return "Einmalig, heute" }
            if Calendar.current.isDateInTomorrow(next) { return "Einmalig, morgen" }
            f.dateFormat = "EEEE, d. MMMM"
            return "Einmalig, \(f.string(from: next))"
        }
        let set = Set(days)
        if set.count == 7 { return "Täglich" }
        if set == [1, 2, 3, 4, 5] { return "Werktags" }
        if set == [6, 7] { return "Am Wochenende" }
        return days.sorted().map { Self.dayNames[$0 - 1] }.joined(separator: ", ")
    }

    /// Nächster Weckzeitpunkt (für einmalige Wecker und die Anzeige).
    func nextFire(after now: Date = Date()) -> Date? {
        let cal = Calendar.current
        if isOnce {
            if let exact { return exact > now ? exact : nil }
            let day = date ?? now
            guard var d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return nil }
            if date == nil && d <= now { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
            return d > now ? d : nil
        }
        for offset in 0...7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: now),
                  let d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
            // Calendar: 1 = Sonntag … 7 = Samstag → in 1 = Montag … 7 = Sonntag umrechnen
            let wd = (cal.component(.weekday, from: d) + 5) % 7 + 1
            if d > now && days.contains(wd) { return d }
        }
        return nil
    }

    /// Wann dieser Wecker heute (zuletzt) geklingelt hat – Basis für die SafeWake-Frist.
    func lastFire(before now: Date = Date()) -> Date? {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now).flatMap { $0 <= now ? $0 : nil }
    }
}

extension WakeAlarm {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 7
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        days = try c.decodeIfPresent([Int].self, forKey: .days) ?? [1, 2, 3, 4, 5]
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        safeWake = try c.decodeIfPresent(Bool.self, forKey: .safeWake) ?? false
        // Wecker von vor dieser Einstellung hatten immer ein Briefing
        briefing = try c.decodeIfPresent(Bool.self, forKey: .briefing) ?? true
        exact = try c.decodeIfPresent(Date.self, forKey: .exact)
        wakeUp = try c.decodeIfPresent(Bool.self, forKey: .wakeUp)
    }

    /// Klingelt dieser Wecker zu denselben Zeiten wie der andere?
    func sameSchedule(as o: WakeAlarm) -> Bool {
        enabled == o.enabled && hour == o.hour && minute == o.minute && days == o.days && date == o.date && exact == o.exact
    }
}

/// Alle Wecker – gespeichert in UserDefaults. Auf iPhone und iPad stellt sie AlarmKit, auf dem Mac klingelt OSKAR selbst (`MacAlarms`).
@Observable
@MainActor
final class AlarmStore {
    static let shared = AlarmStore()
    private(set) var alarms: [WakeAlarm] = []
    var lastError = ""

    private static let key = "wakeAlarms"

    init() { load() }

    /// Nach einem Profil-Import neu einlesen.
    func reload() { load() }

    func alarm(id: UUID) -> WakeAlarm? { alarms.first { $0.id == id } }

    private func load() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.key), let list = try? JSONDecoder().decode([WakeAlarm].self, from: data) {
            alarms = list
        } else if let old = d.string(forKey: "safeWakeAlarmID").flatMap(UUID.init) {
            // Übernahme des bisherigen Einzelweckers
            let map = ["mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7]
            let days = (d.string(forKey: "wakeDays") ?? "mon,tue,wed,thu,fri").split(separator: ",").compactMap { map[String($0)] }
            alarms = [WakeAlarm(id: old, hour: d.object(forKey: "wakeHour") as? Int ?? 7,
                                minute: d.object(forKey: "wakeMinute") as? Int ?? 0, days: days,
                                safeWake: d.bool(forKey: "safeWakeEnabled"), briefing: true)]
            d.removeObject(forKey: "safeWakeAlarmID")
            save()
        }
        // Abgelaufene einmalige Wecker ausschalten – auf dem Mac erst, nachdem `MacAlarms` geprüft hat, ob einer verpasst wurde
        #if !os(macOS)
        var changed = false
        for i in alarms.indices where alarms[i].enabled && alarms[i].isOnce && alarms[i].date != nil && alarms[i].nextFire() == nil {
            alarms[i].enabled = false; changed = true
        }
        if changed { save() }
        #endif
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(alarms), forKey: Self.key)
    }

    // MARK: Ändern

    func upsert(_ alarm: WakeAlarm) async {
        #if os(macOS)
        // Erst alles bis jetzt Fällige nach altem Stand abarbeiten – sonst gälte ein um 9 Uhr eingeschalteter 7-Uhr-Wecker als verpasst
        MacAlarms.shared.settle()
        var a = alarm
        // „Irgendwann um 7“ auf einen festen Tag legen, damit er nur einmal klingelt
        if a.isOnce, a.date == nil, a.exact == nil { a.date = a.nextFire().map { Calendar.current.startOfDay(for: $0) } }
        let old = self.alarm(id: a.id)
        #else
        let a = alarm
        #endif
        if a.label.hasPrefix("Timer ") { SwarmSignal.shared.endTimer() }   // geändert oder ausgeschaltet: der alte Ring stimmt nicht mehr
        if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i] = a } else { alarms.append(a) }
        alarms.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        save()
        #if os(macOS)
        arm(a, old: old)
        #else
        await sync(a)
        #endif
    }

    func setEnabled(_ id: UUID, _ on: Bool) async {
        guard var a = alarm(id: id) else { return }
        a.enabled = on
        // Abgelaufenen einmaligen Wecker beim Einschalten auf den nächsten passenden Tag legen
        if on && a.isOnce && a.nextFire() == nil { a.date = nil; a.exact = nil }
        await upsert(a)
    }

    func delete(_ id: UUID) {
        if alarm(id: id)?.label.hasPrefix("Timer ") == true { SwarmSignal.shared.endTimer() }
        #if os(macOS)
        MacAlarms.shared.settle()
        alarms.removeAll { $0.id == id }
        save()
        MacAlarms.shared.changed(id, scheduleChanged: true)
        #else
        cancelSystemAlarm(id)
        alarms.removeAll { $0.id == id }
        save()
        #endif
    }

    #if os(macOS)
    // MARK: Mac

    private func arm(_ a: WakeAlarm, old: WakeAlarm?) {
        lastError = ""
        let same = old?.sameSchedule(as: a) ?? false
        // Nur umbenannt, während er klingelt oder schlummert? Dann gilt die vergangene Uhrzeit weiter.
        if a.enabled, a.nextFire() == nil, !(same && MacAlarms.shared.isPending(a.id)) {
            lastError = "Dieser Zeitpunkt liegt in der Vergangenheit."
            if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i].enabled = false; save() }
        } else if a.enabled {
            MacAlarms.shared.askForNotices()
        }
        MacAlarms.shared.changed(a.id, scheduleChanged: !same)
    }

    /// Erledigte einmalige Wecker ausschalten, abgelaufene Timer ganz entfernen. Wiederkehrende bleiben, wie sie sind.
    func retire(_ ids: Set<UUID>) {
        guard alarms.contains(where: { ids.contains($0.id) && $0.isOnce && ($0.enabled || $0.isTimer) }) else { return }
        alarms.removeAll { ids.contains($0.id) && $0.isTimer }
        for i in alarms.indices where ids.contains(alarms[i].id) && alarms[i].isOnce { alarms[i].enabled = false }
        save()
    }

    /// Wecker ausschalten, die hier noch nie klingeln konnten (vom iPhone übernommen). `keep`: so schon auf diesem Mac aktiv.
    @discardableResult
    func switchOffForeign(keep: [WakeAlarm] = []) -> Int {
        var off = 0
        for i in alarms.indices where alarms[i].enabled && !keep.contains(alarms[i]) {
            if alarms[i].nextFire() != nil { off += 1 }
            alarms[i].enabled = false
        }
        save()
        return off
    }

    /// Nach einem Wechsel der Zeitzone.
    func move(from old: TimeZone, to new: TimeZone) {
        alarms = alarms.map { AlarmPlan.moved($0, from: old, to: new) }
        alarms.sort { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
        save()
    }
    #endif

    #if !os(macOS)
    // MARK: AlarmKit

    private func sync(_ a: WakeAlarm) async {
        lastError = ""
        cancelSystemAlarm(a.id)
        guard a.enabled else { return }
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            do { try await MorningAlarmScheduler.schedule(a) } catch {
                lastError = error.localizedDescription
                if let i = alarms.firstIndex(where: { $0.id == a.id }) { alarms[i].enabled = false; save() }
            }
        }
        #endif
    }

    private func cancelSystemAlarm(_ id: UUID) {
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) { MorningAlarmScheduler.cancel(id) }
        #endif
    }
    #endif
}
