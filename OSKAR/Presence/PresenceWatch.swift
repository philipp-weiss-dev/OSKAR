#if os(macOS)
import Foundation
import AppKit
import ApplicationServices
import Observation

extension Prefs {
    private static var d: UserDefaults { .standard }
    /// Anwesenheit erkennen (weg / zurück am Mac).
    static var presenceOn: Bool {
        get { d.bool(forKey: "presenceOn") }
        set { d.set(newValue, forKey: "presenceOn") }
    }
    /// Ab so vielen Minuten ohne Eingabe gilt man als weg.
    /// Ab so vielen Sekunden ohne Eingabe gilt man als weg (frei einstellbar, ab 10 s – z. B. zum Testen).
    static var presenceAwaySeconds: Int {
        get {
            if d.object(forKey: "presenceAwaySeconds") != nil { return max(10, d.integer(forKey: "presenceAwaySeconds")) }
            if d.object(forKey: "presenceAwayMinutes") != nil { return max(1, d.integer(forKey: "presenceAwayMinutes")) * 60 } // frühere Einstellung
            return 300
        }
        set { d.set(max(10, newValue), forKey: "presenceAwaySeconds") }
    }

    /// „10 Sekunden“, „5 Minuten“, „1 Minute 30 Sekunden“
    static func durationText(_ seconds: Int) -> String {
        let m = seconds / 60, s = seconds % 60
        let mt = m == 1 ? "1 Minute" : "\(m) Minuten", st = s == 1 ? "1 Sekunde" : "\(s) Sekunden"
        if m == 0 { return st }
        return s == 0 ? mt : "\(mt) \(st)"
    }
    /// Musik beim Weggehen pausieren und beim Zurückkommen fortsetzen (aus: Musik läuft einfach weiter).
    static var presencePauseMusic: Bool {
        get { (d.object(forKey: "presencePauseMusic") as? Bool) ?? false }
        set { d.set(newValue, forKey: "presencePauseMusic") }
    }
    /// „Willkommen zurück“ auch sagen (sonst nur im Chat).
    static var presenceSpeak: Bool {
        get { (d.object(forKey: "presenceSpeak") as? Bool) ?? true }
        set { d.set(newValue, forKey: "presenceSpeak") }
    }
    /// Vor dem Wegmelden kurz per Kamera schauen, ob doch jemand davor sitzt (liest, schaut Video).
    static var presenceCamera: Bool {
        get { d.bool(forKey: "presenceCamera") }
        set { d.set(newValue, forKey: "presenceCamera") }
    }
    /// Nach dem Wegmelden noch einmal per Kamera nachsehen – sitzt man doch noch da, zählt die Abwesenheit nicht.
    static var presenceRecheck: Bool {
        get { (d.object(forKey: "presenceRecheck") as? Bool) ?? true }
        set { d.set(newValue, forKey: "presenceRecheck") }
    }
    /// So viele Sekunden nach dem Wegmelden wird nachgesehen (5…300).
    static var presenceRecheckSeconds: Int {
        get { d.object(forKey: "presenceRecheckSeconds") != nil ? min(300, max(5, d.integer(forKey: "presenceRecheckSeconds"))) : 10 }
        set { d.set(min(300, max(5, newValue)), forKey: "presenceRecheckSeconds") }
    }
    /// Beim Zurückkommen prüfen, ob es eine vertraute Person ist.
    static var presenceVerify: Bool {
        get { d.bool(forKey: "presenceVerify") }
        set { d.set(newValue, forKey: "presenceVerify") }
    }
    /// Bei unbekannter Person den Bildschirm sperren.
    static var presenceLockStranger: Bool {
        get { d.bool(forKey: "presenceLockStranger") }
        set { d.set(newValue, forKey: "presenceLockStranger") }
    }
    /// Foto einer unbekannten Person sofort per iMessage ans eigene iPhone schicken.
    static var presenceSendPhoto: Bool {
        get { d.bool(forKey: "presenceSendPhoto") }
        set { d.set(newValue, forKey: "presenceSendPhoto") }
    }
    /// Eigene Telefonnummer oder Apple-ID-E-Mail (Empfänger des Fotos).
    static var presencePhotoRecipient: String {
        get { d.string(forKey: "presencePhotoRecipient") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "presencePhotoRecipient") }
    }
}

/// Lässt genau einen von mehreren Wegen gewinnen (Ergebnis oder Zeitablauf).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

/// Merkt, wenn du den Mac verlässt und wiederkommst.
///
/// Weg: so lange keine Eingabe (optional: und die Kamera sieht kein Gesicht) oder Bildschirm gesperrt.
/// Dann: Musik pausieren und sich merken, wo du warst. Zurück: optional prüfen, ob es eine vertraute Person ist,
/// dann kurz sagen, wo du warst und was in der Zeit kam, Musik fortsetzen. Unbekannte Personen bekommen nichts
/// vorgelesen; optional wird gesperrt und ein Foto gemacht (auf Wunsch gleich ans iPhone geschickt).
/// Wer nur spricht, statt zu tippen, muss sich genauso ausweisen (`admitVoice`). Alles lokal, ohne KI-Aufrufe.
@MainActor
@Observable
final class PresenceWatch {
    static let shared = PresenceWatch()

    enum State: Equatable { case present, away(since: Date), checking }

    /// Eine unbekannte Person am Mac: Beginn der Sitzung (5 Minuten zählen als eine) und das erste Foto davon.
    struct StrangerVisit: Identifiable, Equatable {
        let id = UUID()
        let date: Date
        var photo: URL?
        /// Schon per iMessage gemeldet (höchstens einmal pro Sitzung).
        var sent = false
    }

    private(set) var state: State = .present
    /// Unbekannte Personen am Mac, werden der vertrauten Person beim nächsten Mal genannt (mit Foto).
    private(set) var strangerVisits: [StrangerVisit] = []
    /// Letzte Meldung (für die Einstellungen).
    private(set) var lastEvent = ""

    /// Text für Chat (und ggf. Sprache).
    @ObservationIgnored var onWelcome: ((String, _ speak: Bool) -> Void)?
    /// Wie `onWelcome`, dazu die Fotos unbekannter Personen aus der Abwesenheit. Ist es gesetzt, wird nur das gerufen.
    @ObservationIgnored var onWelcomePhotos: ((String, _ speak: Bool, _ photos: [URL]) -> Void)?
    /// Zurück bei einer vertrauten Person (oder ohne Prüfung) – z. B. für Situations-Erinnerungen „wenn ich wieder da bin“.
    @ObservationIgnored var onTrustedReturn: (() -> Void)?
    /// Abwesenheit steht fest (nicht nur vorläufig) – z. B. freihändiges Zuhören beenden, solange niemand da ist.
    /// Kommt auch bei jeder abgewiesenen Stimme, jeder unbekannten Person und jedem Sperren des Bildschirms
    /// (also mehrfach pro Abwesenheit) – der Empfänger muss das vertragen (idempotent).
    @ObservationIgnored var onAway: (() -> Void)?

    /// Freihändiges Gespräch (Gesprächsmodus, Haru) jetzt nicht starten: Die Prüfung ist eingerichtet, aber
    /// niemand Vertrautes gilt als da (weg, gerade in Prüfung oder zurück, ohne sicher erkannt zu sein).
    var blocksHandsFree: Bool {
        guard Prefs.presenceOn, timer != nil, Prefs.presenceVerify, FaceGate.shared.isTrained else { return false }
        return state != .present || unverified
    }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var leftAt: (app: String, title: String)?
    @ObservationIgnored private var pausedMusic = false
    @ObservationIgnored private var lastCameraLook = Date.distantPast
    @ObservationIgnored private var faceSeenAt = Date.distantPast
    @ObservationIgnored private var lockedByScreen = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Nach einer erfolglosen Prüfung (Fremder, kein Gesicht) erst nach dieser Zeit erneut die Kamera nutzen.
    @ObservationIgnored private var nextCheck = Date.distantPast
    @ObservationIgnored private var lookingWhileAway = false
    @ObservationIgnored private var unsureCount = 0
    /// Weg gemeldet, aber noch nicht per Kamera bestätigt – kommt man in der Zeit zurück, zählt es nicht.
    @ObservationIgnored private var provisional = false
    @ObservationIgnored private var rechecking = false
    /// Nach „doch da“ vor dem nächsten Wegmelden per Kamera schauen (bis wieder eine Eingabe kommt).
    @ObservationIgnored private var watchWithCamera = false
    /// Zuletzt hat jemand mit OSKAR gesprochen (zählt als Aktivität, aber nicht blind als Anwesenheit).
    @ObservationIgnored private var voiceAt = Date.distantPast
    @ObservationIgnored private var voiceLookAt = Date.distantPast
    @ObservationIgnored private var voiceLooking = false
    /// Stimme zuletzt einer vertrauten Person vor der Kamera zugeordnet / abgewiesen.
    @ObservationIgnored private var voiceTrustedAt = Date.distantPast
    @ObservationIgnored private var voiceDeniedAt = Date.distantPast
    /// `noteVoice` hat schon eine Prüfung angestoßen (Haru meldet sich oft – nicht jedes Mal neu).
    @ObservationIgnored private var voiceAdmitting = false
    /// Diese Abwesenheit wurde schon als feststehend gemeldet (nur die normale Bestätigung – Abweisungen melden immer).
    @ObservationIgnored private var awayConfirmedFor: Date?
    /// Als zurück gezählt, obwohl die Kamera niemanden sicher erkannt hat (dreimal unsicher bei Eingabe, ohne Sperre):
    /// Stimme gilt dann erst nach einem Blick in die Kamera.
    @ObservationIgnored private var unverified = false
    /// Letzte echte (Hardware-)Eingabe – OSKARs eigene Klicks und Tastendrücke zählen nicht.
    @ObservationIgnored private var realInputAt = Date()
    @ObservationIgnored private var loggedStillThere = false

    private init() {}

    func start() {
        guard Prefs.presenceOn, timer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Bildschirm sperren/entsperren = sofort weg/zurück (Entsperren ist schon eine Anmeldung → keine Gesichtsprüfung)
        let dnc = DistributedNotificationCenter.default()
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screenLocked() }
        })
        observers.append(dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.comeBack(authenticated: true) }
        })
        PresenceLog.add("an (weg nach \(Prefs.durationText(Prefs.presenceAwaySeconds)))")
    }

    private func screenLocked() {
        lockedByScreen = true
        // War man schon vorläufig weg, ist es jetzt sicher
        if provisional, case .away(let since) = state { provisional = false; pauseMusic(); awayConfirmedFor = since }
        let wasPresent = state == .present
        leave(reason: "Bildschirm gesperrt") // meldet selbst `onAway`, wenn man bis eben da war
        // Gesperrter Bildschirm beendet freihändiges Zuhören immer – auch wenn die Abwesenheit schon feststand
        if !wasPresent { onAway?() }
    }

    func stop() {
        provisional = false; watchWithCamera = false; unverified = false
        voiceAt = .distantPast; voiceTrustedAt = .distantPast; voiceDeniedAt = .distantPast
        timer?.invalidate(); timer = nil
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
        state = .present
    }

    func restart() { stop(); start() }

    // MARK: Ablauf

    /// Sekunden seit der letzten echten Eingabe. Nur Hardware (`.hidSystemState`) statt der ganzen Sitzung – und
    /// OSKARs eigene Ereignisse (Mac-Steuerung) werden herausgerechnet: Die postet es ins HID-System, dort sehen sie
    /// aus wie Tastatur und Maus (siehe `SyntheticInput`). Fällt die letzte Eingabe in das Zeitfenster einer eigenen,
    /// gilt weiter die letzte echte.
    private func inputIdle() -> TimeInterval {
        let now = Date()
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        let last = now.addingTimeInterval(-idle)
        if let own = SyntheticInput.lastPosted, last > own.addingTimeInterval(-0.5), last < own.addingTimeInterval(1) {
            return max(0, now.timeIntervalSince(realInputAt))
        }
        realInputAt = last
        return idle
    }

    private func tick() {
        let idle = inputIdle()
        switch state {
        case .present:
            rememberPlace()
            if idle < 5 { watchWithCamera = false; loggedStillThere = false }
            let limit = TimeInterval(Prefs.presenceAwaySeconds)
            let look = min(60, limit) // Kamera-Blick höchstens einmal pro Minute, bei kurzer Einstellung öfter
            guard idle >= limit else { return }
            // Nur Stimme, keine Eingabe: Zählt als Aktivität, aber nicht blind – sonst redet nach dem Weggehen
            // einfach jemand anderes weiter. Mit angelernten Personen muss eine davon vor der Kamera sitzen.
            let voice = Date().timeIntervalSince(voiceAt) < limit
            if voice, Prefs.presenceVerify, FaceGate.shared.isTrained {
                if !loggedStillThere { loggedStillThere = true; PresenceLog.add("Keine Eingabe, aber kürzlich Stimme – Kamera prüft, wer spricht") }
                lookWhileTalking(every: look)
                return
            }
            // Mitschauen über die Kamera sieht gerade jemanden (Hausaufgaben, Backen) → da, ohne eigene Kameraprüfung
            if CopilotSession.shared.personSeen(within: look) {
                if !loggedStillThere { loggedStillThere = true; PresenceLog.add("Keine Eingabe, aber Mitschauen sieht jemanden – gilt als da") }
                return
            }
            // Mit Kamera: sitzt doch jemand davor (liest, schaut ein Video)? Dann nicht weg.
            if Prefs.presenceCamera || watchWithCamera {
                if Date().timeIntervalSince(faceSeenAt) < look { return }
                if Date().timeIntervalSince(lastCameraLook) > look {
                    lastCameraLook = Date()
                    Task {
                        let faces = await FaceCamera.faces(count: 1, timeout: 2)
                        if faces == 0 { self.leave(reason: "\(Prefs.durationText(Prefs.presenceAwaySeconds)) keine Eingabe, niemand vor der Kamera") }
                        else {
                            // Einmal pro Ruhephase festhalten, warum OSKAR nicht „weg“ meldet
                            if !self.loggedStillThere { self.loggedStillThere = true; PresenceLog.add("Keine Eingabe, aber Gesicht vor der Kamera – gilt als da") }
                            self.faceSeenAt = Date()
                        }
                    }
                }
                return
            }
            if voice { return } // ohne Kamera zählt die Stimme als Anwesenheit
            leave(reason: "\(Prefs.durationText(Prefs.presenceAwaySeconds)) keine Eingabe")
        case .away:
            if rechecking { break } // Kamera ist gerade beim Nachsehen
            if idle < 5, !lockedByScreen, Date() > nextCheck {
                PresenceLog.add("Eingabe während der Abwesenheit – prüfe, wer da ist")
                Task { await comeBack(authenticated: false, byInput: true) }
            }
            // Auch ohne Eingabe einmal pro Minute schauen: Setzt sich jemand nur hin (liest), zählt das als zurück.
            // Ein Vorbeigehender zählt nicht – das Gesicht muss in zwei Bildern im Abstand von ~1 s zu sehen sein.
            else if Prefs.presenceCamera, !lockedByScreen, !lookingWhileAway, Date() > nextCheck,
                    Date().timeIntervalSince(lastCameraLook) >= 60 {
                lastCameraLook = Date()
                lookingWhileAway = true
                Task {
                    let faces = await FaceCamera.faces(count: 2, timeout: 3)
                    self.lookingWhileAway = false
                    guard faces >= 2 else { return }
                    PresenceLog.add("Gesicht vor der Kamera, ohne Eingabe")
                    await self.comeBack(authenticated: false)
                }
            }
        case .checking:
            break
        }
    }

    /// Vorderste App und Fenstertitel festhalten, solange man da ist (beim Weggehen ist es der letzte Stand).
    private func rememberPlace() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        leftAt = (front.localizedName ?? "", Self.windowTitle(front.processIdentifier) ?? "")
    }

    /// `confirmed`: sicher weg (z. B. Unbekannte Person vor der Kamera) – ohne vorläufiges Nachsehen.
    private func leave(reason: String, confirmed: Bool = false) {
        guard state == .present else { return }
        let since = Date()
        state = .away(since: since)
        watchWithCamera = false; unverified = false
        // Gesperrt hat man selbst – da gibt es nichts nachzusehen
        provisional = !confirmed && Prefs.presenceRecheck && !lockedByScreen
        lastEvent = "Weg seit \(Self.time(since)) – \(reason)" + (provisional ? " (Kamera sieht in \(Prefs.durationText(Prefs.presenceRecheckSeconds)) nochmal nach)" : "")
        PresenceLog.add("weg (\(reason))\(provisional ? " – vorläufig" : "")")
        if provisional { Task { await recheck(since: since) } } else { pauseMusic(); confirmAway(since) }
    }

    /// Abwesenheit steht fest → einmal pro Abwesenheit melden.
    private func confirmAway(_ since: Date) {
        guard awayConfirmedFor != since else { return }
        awayConfirmedFor = since
        onAway?()
    }

    /// Stimme abgewiesen bzw. unbekannte Person erkannt: Abwesenheit steht fest, und `onAway` kommt jedes Mal –
    /// nicht nur beim ersten Mal. Sonst liefe ein Gespräch, das erst nach der Bestätigung begonnen wurde
    /// (z. B. jemand Fremdes startet den Gesprächsmodus), einfach weiter.
    private func denyAway(_ since: Date) {
        awayConfirmedFor = since
        onAway?()
    }

    /// Man spricht mit OSKAR, tippt aber nicht: höchstens einmal pro `every` Sekunden nachsehen, wer davor sitzt.
    private func lookWhileTalking(every look: TimeInterval) {
        guard !voiceLooking, Date().timeIntervalSince(voiceTrustedAt) >= look, Date().timeIntervalSince(voiceLookAt) >= look else { return }
        voiceLooking = true
        voiceLookAt = Date(); lastCameraLook = Date()
        Task {
            let (verdict, photo) = await FaceGate.shared.check(withPhoto: true)
            self.voiceLooking = false
            guard self.state == .present else { return }
            switch verdict {
            case .trusted:
                self.voiceTrustedAt = Date(); self.faceSeenAt = Date(); self.unverified = false
            case .stranger:
                self.leave(reason: "nur Stimme – unbekannte Person vor der Kamera", confirmed: true)
                guard case .away(let since) = self.state else { return }
                self.state = .checking
                self.nextCheck = Date().addingTimeInterval(60)
                await self.strangerSeen(photo: photo, "Unbekannte Person spricht mit OSKAR", lock: Prefs.presenceLockStranger)
                self.lastEvent = "Unbekannte Person spricht mit OSKAR um \(Self.time(Date()))\(Prefs.presenceLockStranger ? " – gesperrt" : "")"
                self.state = .away(since: since)
                self.denyAway(since)
            case .noFace, .unsure:
                self.leave(reason: "nur Stimme, niemand Vertrautes vor der Kamera")
            }
        }
    }

    // MARK: Stimme

    /// Jemand hat mit OSKAR gesprochen (erkannte Äußerung, Haru-Gespräch). Zählt als Aktivität – solange
    /// niemand tippt, schaut OSKAR mit angelernten Personen aber regelmäßig nach, wer da spricht.
    /// Ist man gerade weg (z. B. Haru redet weiter, ohne vorher `admitVoice` zu fragen), wird wie bei `admitVoice`
    /// nachgesehen: vertraut → zurück; sonst abgewiesen und `onAway` (→ Zuhören beenden), bei Unbekannten mit Foto/Sperre.
    func noteVoice() {
        voiceAt = Date()
        guard case .away = state, timer != nil, !voiceAdmitting else { return }
        voiceAdmitting = true
        Task { _ = await self.admitVoice(); self.voiceAdmitting = false }
    }

    /// Darf diese Spracheingabe verarbeitet werden? Stimme erzeugt keine Tastatur-/Mauseingabe – ohne diese Prüfung
    /// könnte jeder mit OSKAR reden, während man weg ist, und bekäme private Antworten.
    /// Ist man weg und sind vertraute Personen angelernt (mit „Prüfen, wer zurückkommt“), entscheidet die Kamera:
    /// vertraut → zurück (Willkommen) und erlaubt; sonst abgewiesen und `onAway`. Nur bei einer unbekannten Person
    /// wird der Besuch samt Foto gemerkt und ggf. gesperrt – Stimme ohne Gesicht ist kein Eindringling.
    func admitVoice() async -> Bool {
        guard Prefs.presenceOn, timer != nil else { return true }
        let secured = Prefs.presenceVerify && FaceGate.shared.isTrained
        // Läuft gerade eine Prüfung (Zurückkommen, Nachsehen)? Kurz auf ihr Ergebnis warten.
        let until = Date().addingTimeInterval(6)
        while state == .checking || rechecking, Date() < until { try? await Task.sleep(for: .milliseconds(200)) }
        switch state {
        case .present:
            if secured, unverified, Date().timeIntervalSince(voiceTrustedAt) >= 30 {
                return await checkUnverifiedVoice()
            }
            voiceAt = Date()
            return true
        case .checking:
            return !secured // hängt noch – lieber nichts verraten
        case .away(let since):
            if rechecking { return !secured }
            guard secured else {
                // Ohne Prüfung ist nichts abzusichern – Stimme heißt: wieder da (bei gesperrtem Bildschirm erst beim Entsperren)
                voiceAt = Date()
                if !lockedByScreen { await comeBack(authenticated: false) }
                return true
            }
            if Date().timeIntervalSince(voiceTrustedAt) < 30 { voiceAt = Date(); return true }
            if Date().timeIntervalSince(voiceDeniedAt) < 15 { // eben erst abgewiesen – nicht jedes Wort neu prüfen
                denyAway(since)
                return false
            }
            return await checkVoice(since: since)
        }
    }

    /// Zurück, aber nie sicher erkannt: Stimme erst zulassen, wenn die Kamera jemand Vertrautes sieht.
    /// Sonst abweisen (nichts verraten) – Foto, Meldung und Sperre bleiben echten Unbekannten vorbehalten.
    private func checkUnverifiedVoice() async -> Bool {
        if Date().timeIntervalSince(voiceDeniedAt) < 15 { onAway?(); return false }
        lastCameraLook = Date()
        let verdict = await FaceGate.shared.check()
        if case .trusted = verdict {
            unverified = false
            voiceTrustedAt = Date(); voiceAt = Date(); faceSeenAt = Date()
            return true
        }
        voiceDeniedAt = Date()
        lastEvent = "Stimme, aber niemand sicher erkannt um \(Self.time(Date())) – nichts verraten"
        PresenceLog.add("zurück, aber nicht sicher erkannt – Spracheingabe abgewiesen")
        onAway?()
        return false
    }

    private func checkVoice(since: Date) async -> Bool {
        state = .checking
        lastCameraLook = Date()
        let (verdict, photo) = await FaceGate.shared.check(withPhoto: true)
        if case .trusted(let name) = verdict {
            voiceTrustedAt = Date(); voiceAt = Date()
            unsureCount = 0
            state = .away(since: since)
            // Bildschirm gesperrt: antworten ja, zurück ist man aber erst beim Entsperren
            if !lockedByScreen { await comeBack(authenticated: true, knownName: name) }
            return true
        }
        voiceDeniedAt = Date()
        let lock = Prefs.presenceLockStranger && !lockedByScreen && verdict != .noFace
        let what = switch verdict {
        case .stranger: "Unbekannte Person spricht mit OSKAR"
        case .noFace: "Stimme ohne erkennbares Gesicht"
        default: "Stimme, aber niemand sicher erkannt"
        }
        lastEvent = "\(what) um \(Self.time(Date())) – nichts verraten\(lock ? ", gesperrt" : "")"
        PresenceLog.add("\(what) – Spracheingabe abgewiesen")
        switch verdict {
        case .stranger:
            nextCheck = Date().addingTimeInterval(60)
            await strangerSeen(photo: photo, what, lock: lock)
        case .unsure:
            if lock { Self.lockScreen() }
        default:
            // Stimme ohne Gesicht: meist man selbst außer Sichtweite, ein Fernseher oder Harus Echo – kein
            // Eindringling. Nur abweisen und weg bleiben (kein Besuch, kein Foto, keine iMessage, keine Sperre).
            break
        }
        state = .away(since: since)
        if provisional { provisional = false; pauseMusic() }
        denyAway(since)
        return false
    }

    // MARK: Unbekannte Personen

    /// Unbekannte Person (oder Eingabe ohne erkennbares Gesicht), während man weg ist: Besuch merken,
    /// Foto sichern (das erste der Sitzung) und ggf. ans iPhone schicken, dann ggf. sperren.
    /// Gesichert wird vor dem Sperren – die Fotos liegen mit Dateischutz, der greift bei gesperrtem Mac.
    private func strangerSeen(photo: CGImage?, _ what: String, lock: Bool) async {
        let now = Date()
        if let last = strangerVisits.last, now.timeIntervalSince(last.date) <= 300 {
            // dieselbe Sitzung nicht mehrfach zählen
        } else {
            strangerVisits.append(StrangerVisit(date: now))
        }
        let visit = strangerVisits[strangerVisits.count - 1]
        let recipient = Prefs.presencePhotoRecipient
        let send = Prefs.presenceSendPhoto && !recipient.isEmpty && !visit.sent
        var shareURL: URL?
        if visit.photo == nil, let photo {
            let saved = await StrangerPhotos.shared.save(photo, at: now, share: send)
            shareURL = saved.shareURL
            if let i = strangerVisits.firstIndex(where: { $0.id == visit.id }) { strangerVisits[i].photo = saved.url }
        }
        if lock { Self.lockScreen() }
        guard send else { return }
        if let i = strangerVisits.firstIndex(where: { $0.id == visit.id }) { strangerVisits[i].sent = true }
        let text = "OSKAR: Um \(Self.time(now)) war jemand Unbekanntes an deinem Mac (\(what))\(lock ? " – Bildschirm gesperrt" : "")."
        Task.detached { _ = await StrangerPhotos.send(text: text, photo: shareURL, to: recipient) }
    }

    private func pauseMusic() {
        guard Prefs.presencePauseMusic else { return }
        Task {
            if await SpotifyService.isAnythingPlaying() == true {
                _ = await SpotifyService.control("pause")
                self.pausedMusic = true
            }
        }
    }

    /// Einige Sekunden nach dem Wegmelden nochmal hinsehen. Sitzt man doch da, zählt die Abwesenheit nicht
    /// (kein Willkommen, Musik läuft durchgehend weiter); sonst ist man jetzt wirklich weg.
    private func recheck(since: Date) async {
        try? await Task.sleep(for: .seconds(Prefs.presenceRecheckSeconds))
        guard state == .away(since: since), provisional else { return }
        if lockedByScreen { provisional = false; pauseMusic(); confirmAway(since); return }
        rechecking = true
        lastCameraLook = Date()
        let there: Bool
        var stranger: CGImage?? = nil
        if Prefs.presenceVerify, FaceGate.shared.isTrained {
            // Mit angelernten Personen: nur eine vertraute Person hebt die Abwesenheit auf
            let (verdict, photo) = await FaceGate.shared.check(withPhoto: true)
            if case .trusted = verdict { there = true } else { there = false }
            if verdict == .stranger { stranger = .some(photo) }
        } else {
            there = await FaceCamera.faces(count: 2, timeout: 3) >= 2
        }
        guard state == .away(since: since), provisional else { rechecking = false; return }
        provisional = false
        if let photo = stranger {
            // Kaum weg, sitzt schon jemand Unbekanntes davor
            nextCheck = Date().addingTimeInterval(60)
            await strangerSeen(photo: photo, "Unbekannte Person am Mac", lock: Prefs.presenceLockStranger)
            lastEvent = "Unbekannte Person am Mac um \(Self.time(Date()))\(Prefs.presenceLockStranger ? " – gesperrt" : "")"
            PresenceLog.add("weg bestätigt – unbekannte Person vor der Kamera")
            rechecking = false
            pauseMusic()
            denyAway(since)
            return
        }
        rechecking = false
        if there {
            state = .present
            unverified = false
            watchWithCamera = true
            faceSeenAt = Date()
            lastEvent = "Doch da (Kamera, \(Self.time(Date()))) – Abwesenheit nicht gezählt"
            PresenceLog.add("doch da – nicht gezählt")
        } else {
            lastEvent = "Weg seit \(Self.time(since)) – von der Kamera bestätigt"
            PresenceLog.add("weg bestätigt")
            pauseMusic()
            confirmAway(since)
        }
    }

    /// `byInput`: ausgelöst durch Tastatur/Maus – dann muss auch jemand Erkanntes davor sitzen.
    /// `knownName`: schon erkannt (z. B. per Kamera beim Sprechen).
    private func comeBack(authenticated: Bool, byInput: Bool = false, knownName: String? = nil) async {
        guard case .away(let since) = state else { lockedByScreen = false; return }
        lockedByScreen = false
        state = .checking
        var name: String? = knownName
        if !authenticated, !(Prefs.presenceVerify && FaceGate.shared.isTrained) {
            PresenceLog.add(Prefs.presenceVerify ? "Keine Gesichtsprüfung: niemand angelernt (mit aktuellem Verfahren)" : "Keine Gesichtsprüfung: „Prüfen, wer zurückkommt“ ist aus")
        }
        if Prefs.presenceVerify, !authenticated, FaceGate.shared.isTrained {
            let (verdict, photo) = await FaceGate.shared.check(withPhoto: true)
            PresenceLog.add("Gesichtsprüfung: \(verdict)\(byInput ? " (mit Eingabe)" : "")")
            if verdict != .unsure { unsureCount = 0 }
            switch verdict {
            case .trusted(let n): name = n
            case .unsure:
                // Weder sicher erkannt noch sicher fremd (Licht, Winkel) → nichts verraten, gleich nochmal.
                // Nach drei Versuchen mit Eingabe zurück, aber ohne Zusammenfassung (keine privaten Infos) und
                // ungeprüft – Stimme gilt dann erst nach einem Blick in die Kamera (`unverified`).
                unsureCount += 1
                if unsureCount < 3 {
                    nextCheck = Date().addingTimeInterval(15)
                    lastEvent = "Nicht sicher erkannt – prüfe gleich nochmal"
                    state = .away(since: since)
                    return
                }
                unsureCount = 0
                if byInput, Prefs.presenceLockStranger {
                    await lockAway(since: since, "Eingabe, aber dreimal nicht sicher erkannt", photo: photo)
                    return
                }
                guard byInput else {
                    // Nur jemand vor der Kamera, ohne Eingabe: kein Grund, „zurück“ anzunehmen – weg bleiben,
                    // später wieder hinsehen. Tippt die Person, entscheidet der Weg über die Eingabe.
                    nextCheck = Date().addingTimeInterval(60)
                    lastEvent = "Jemand vor der Kamera, dreimal nicht sicher erkannt – gilt weiter als weg"
                    PresenceLog.add("dreimal nicht sicher erkannt, keine Eingabe – bleibt weg")
                    state = .away(since: since)
                    return
                }
                state = .present
                unverified = true
                lastEvent = "Zurück um \(Self.time(Date())) – nicht sicher erkannt, ohne Zusammenfassung"
                PresenceLog.add("nicht sicher erkannt – ohne Zusammenfassung")
                return
            case .stranger:
                nextCheck = Date().addingTimeInterval(60)
                lastEvent = "Unbekannte Person am Mac um \(Self.time(Date()))"
                PresenceLog.add("unbekannte Person – keine Zusammenfassung")
                await strangerSeen(photo: photo, "Unbekannte Person am Mac", lock: Prefs.presenceLockStranger)
                state = .away(since: since) // für OSKAR ist der Nutzer weiter weg
                if provisional { provisional = false; pauseMusic() }
                denyAway(since)
                return
            case .noFace:
                // Jemand tippt oder bewegt die Maus, aber kein Gesicht vor der Kamera → nicht erkannt → sperren
                if byInput, Prefs.presenceLockStranger {
                    await lockAway(since: since, "Eingabe ohne erkennbares Gesicht", photo: photo)
                    return
                }
                // Niemand im Bild (z. B. nur die Maus bewegt) → noch nichts verraten, beim nächsten Tick erneut
                nextCheck = Date().addingTimeInterval(20)
                state = .away(since: since)
                return
            }
        }
        state = .present
        unverified = false
        if provisional {
            // Zurück, bevor die Kamera nachsehen konnte → zählt nicht als Abwesenheit
            provisional = false
            lastEvent = "Zurück nach \(Prefs.durationText(Int(Date().timeIntervalSince(since)))) – nicht gezählt"
            PresenceLog.add("gleich wieder da – nicht gezählt")
            if pausedMusic { pausedMusic = false; _ = await SpotifyService.control("resume") }
            return
        }
        lastEvent = "Zurück um \(Self.time(Date()))\(name.map { " – \($0) erkannt" } ?? "")"
        PresenceLog.add("zurück nach \(Int(Date().timeIntervalSince(since) / 60)) min")
        if pausedMusic {
            pausedMusic = false
            _ = await SpotifyService.control("resume")
        }
        onTrustedReturn?()
        // Sichtbar bemerken, dass du wieder da bist: aufmerken und kurz herzlich
        SwarmSignal.shared.gesture(.perk)
        SwarmSignal.shared.feel(.zuneigung, hold: 3)
        CloneVoiceServer.shared.warmIfIdle()
        let (text, photos) = await welcome(since: since, name: name)
        PresenceLog.add("\(text)")
        if let f = onWelcomePhotos { f(text, Prefs.presenceSpeak, photos) } else { onWelcome?(text, Prefs.presenceSpeak) }
    }

    /// Niemand Vertrautes erkannt, aber der Mac wird benutzt → Foto, sperren, für OSKAR bleibt man weg.
    private func lockAway(since: Date, _ reason: String, photo: CGImage?) async {
        nextCheck = Date().addingTimeInterval(60)
        lastEvent = "\(reason) um \(Self.time(Date())) – gesperrt"
        PresenceLog.add("\(reason) – sperre")
        await strangerSeen(photo: photo, reason, lock: true)
        state = .away(since: since)
        if provisional { provisional = false; pauseMusic() }
        denyAway(since)
    }

    #if DEBUG
    /// Test: weg und (entsperrt) zurück, ohne Minuten zu warten.
    func debugCycle(awayFor seconds: Double) async {
        rememberPlace()
        leave(reason: "Test")
        if case .away(let since) = state { state = .away(since: since.addingTimeInterval(-seconds)) }
        try? await Task.sleep(for: .seconds(2))
        await comeBack(authenticated: true)
    }
    #endif

    // MARK: Willkommen

    private func welcome(since: Date, name: String?) async -> (String, [URL]) {
        let seconds = Int(Date().timeIntervalSince(since))
        let minutes = seconds / 60
        let owner = Prefs.userName.trimmingCharacters(in: .whitespaces)
        // Name nur, wenn es nicht ohnehin der Nutzer selbst ist
        let who = name.flatMap { $0.caseInsensitiveCompare(owner) == .orderedSame ? nil : $0 } ?? (owner.isEmpty ? nil : owner)
        var parts = ["Willkommen zurück\(who.map { ", \($0)" } ?? "")."]
        parts.append(minutes < 1 ? "Du warst \(seconds) Sekunden weg."
                     : minutes < 60 ? "Du warst \(minutes == 1 ? "eine Minute" : "\(minutes) Minuten") weg."
                     : "Du warst gut \(minutes / 60 == 1 ? "eine Stunde" : "\(minutes / 60) Stunden") weg.")
        if let l = leftAt, !l.app.isEmpty {
            let title = l.title.trimmingCharacters(in: .whitespaces)
            parts.append(title.isEmpty || title == l.app ? "Zuletzt warst du in \(l.app)." : "Zuletzt warst du in \(l.app) bei „\(title.prefix(60))“.")
        }
        if let mail = await Self.newMail(since: since) { parts.append(mail) }
        if let next = await Self.nextEvent() { parts.append(next) }
        // Alle offenen Besuche – auch aus einer früheren Abwesenheit, die ohne Willkommen endete (nicht sicher
        // erkannt, Anwesenheit aus- und wieder eingeschaltet). Geleert wird die Liste nur hier.
        let others = strangerVisits
        if !others.isEmpty {
            let photos = others.contains { $0.photo != nil }
            // Ältere Besuche mit Tag, damit klar ist, dass sie nicht aus dieser Abwesenheit stammen
            let when = others.map { v in
                Calendar.current.isDateInToday(v.date) ? "um \(Self.time(v.date))"
                    : Calendar.current.isDateInYesterday(v.date) ? "gestern um \(Self.time(v.date))"
                    : "am \(Self.day(v.date)) um \(Self.time(v.date))"
            }.joined(separator: " und ")
            parts.append("Übrigens: \(when.prefix(1).uppercased() + when.dropFirst()) saß jemand Unbekanntes am Mac\(photos ? " – Foto anbei" : "").")
        }
        strangerVisits = []
        return (parts.joined(separator: " "), others.compactMap(\.photo))
    }

    /// Neue Mails seit `since` – nur wenn Mail schon läuft (startet die App nicht).
    private static func newMail(since: Date) async -> String? {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").first != nil else { return nil }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "presenceSkipMail") { return nil }
        #endif
        let secs = Int(Date().timeIntervalSince(since))
        let script = """
        tell application "Mail"
            set d to (current date) - \(secs)
            set ms to (messages of inbox whose date received > d)
            set out to (count of ms) as text
            repeat with m in items 1 thru (minimum of {2, count of ms}) of ms
                set out to out & linefeed & (extract name from sender of m)
            end repeat
            return out
        end tell
        """
        // Höchstens 5 s – hängt Mail, kommt das Willkommen trotzdem (das Skript läuft dann einfach ins Leere)
        let result: String? = await withCheckedContinuation { cont in
            let once = Once()
            DispatchQueue.global(qos: .userInitiated).async {
                var err: NSDictionary?
                let r = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue
                if once.claim() { cont.resume(returning: r) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if once.claim() { cont.resume(returning: nil) } }
        }
        guard let lines = result?.split(separator: "\n").map(String.init), let n = Int(lines.first ?? ""), n > 0 else { return nil }
        let from = lines.dropFirst().filter { !$0.isEmpty }
        let who = from.isEmpty ? "" : " – \(n == 1 ? "von" : "unter anderem von") \(from.joined(separator: " und "))"
        return n == 1 ? "In der Zeit kam eine Mail\(who)." : "In der Zeit kamen \(n) Mails\(who)."
    }

    /// Nächster Termin in den kommenden zwei Stunden.
    private static func nextEvent() async -> String? {
        let now = Date()
        guard let e = try? await CalendarService.shared.events(from: now, to: now.addingTimeInterval(2 * 3600))
            .filter({ !$0.allDay && $0.start > now }).min(by: { $0.start < $1.start }) else { return nil }
        let m = Int(e.start.timeIntervalSince(now) / 60)
        return m <= 1 ? "Gleich beginnt „\(e.title)“." : "In \(m) Minuten: „\(e.title)“."
    }

    // MARK: Hilfen

    private static func time(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d)
    }

    private static func day(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "dd.MM."; return f.string(from: d)
    }

    private static func windowTitle(_ pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var w: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &w) == .success,
              let window = w, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &t) == .success else { return nil }
        return t as? String
    }

    /// Sperrt den Bildschirm sofort (wie Ctrl-Cmd-Q).
    static func lockScreen() {
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            let r = unsafeBitCast(sym, to: Fn.self)()
            PresenceLog.add("Bildschirm sperren (Rückgabe \(r))")
            return
        }
        PresenceLog.add("Sperren über Systemfunktion nicht möglich – schalte nur den Bildschirm aus")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        try? p.run()
    }
}
/// Protokoll der Anwesenheit (letzte 300 Einträge): Warum OSKAR „weg“, „zurück“ oder „gesperrt“ entschieden hat.
@MainActor
enum PresenceLog {
    private static let key = "presenceLog"
    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ s: String) {
        SpotifyService.log("Anwesenheit: \(s)")
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.dateFormat = "dd.MM. HH:mm:ss"
        var l = lines
        l.append("\(f.string(from: Date()))  \(s)")
        UserDefaults.standard.set(Array(l.suffix(300)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

#endif
