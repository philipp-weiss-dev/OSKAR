import AVFoundation
import CoreGraphics
import Foundation
import Observation

/// Mitschauen: OSKAR begleitet eine Tätigkeit über Kamera oder Bildschirm.
///
/// Das lokale Auge (`SceneEye`) läuft ständig und kostet nichts; nur an Schlüsselmomenten – Schritt vermutlich fertig,
/// Szene verändert, lange Stillstand, Nachsehen nach einem Fehler, Routineblick, Frage des Nutzers – geht *ein* Bild an
/// Claude. Ob OSKAR dann spricht, entscheiden die Takt-Regeln hier (Standard: Schweigen).
@MainActor @Observable
final class CopilotSession {
    static let shared = CopilotSession()

    private(set) var active = false
    private(set) var profile = CopilotProfile.free
    /// Wie stark OSKAR von sich aus spricht – live änderbar, je Profil gemerkt.
    var chattiness = CopilotChattiness.reserved {
        didSet {
            guard active else { return }
            chattiness.save(for: profile)
            if !intervalManual { checkInterval = profile.defaultInterval(chattiness) }
        }
    }
    /// Ziel – vom Nutzer jederzeit änderbar.
    var goal = ""
    private(set) var source: CopilotSourceChoice = .screen
    private(set) var status = ""
    private(set) var lastObservation = ""
    private(set) var lastSaid = ""
    private(set) var steps: [String] = []
    private(set) var stepIndex = 0
    private(set) var looks = 0
    private(set) var tokensIn = 0
    private(set) var tokensOut = 0
    /// Gerade geht ein Bild raus (Anzeige + Schwarm).
    private(set) var looking = false
    /// Vorschau fürs Fenster (~1 Bild pro Sekunde).
    private(set) var preview: CGImage?
    /// Laufende Messwert-Wache („Mehl: 180 / 250 g“) für die Anzeige.
    private(set) var watchText = ""
    /// Der nächste Mikroschritt – immer sichtbar.
    /// Vom Modell vorgeschlagen bzw. vom Nutzer festgelegt (`manualNextStep` hat Vorrang).
    private(set) var autoNextStep = ""
    var manualNextStep: String?
    var nextStep: String { manualNextStep ?? autoNextStep }
    /// Schritte vom Nutzer bearbeitet → das Modell überschreibt sie nicht mehr.
    private(set) var stepsManual = false
    /// Messwert-Wache vom Nutzer gesetzt → das Modell ändert/beendet sie nicht.
    private(set) var watchManual = false
    /// Angebotener Timer für eine Wartezeit (Abkühlen …) – „ja“ oder der Knopf stellt ihn.
    private(set) var offeredTimer: (minutes: Int, label: String)?
    /// Rezept von einem Link – exakt übernommen, Schritte gelten als vom Nutzer festgelegt.
    private(set) var recipe: CopilotRecipe?
    /// Bereits angebotene Wartezeiten (nicht zweimal fragen).
    @ObservationIgnored private var offeredLabels: Set<String> = []
    /// Von Hand überschriebene Einstellungen (je Aufgabe gemerkt).
    var tuning = CopilotTuning() { didSet { if active { tuning.save(for: profile) } } }
    /// Sekunden zwischen zwei Blicken (mind. 1). Standard je Modus, manuell änderbar (wird je Aufgabe gemerkt).
    var checkInterval: TimeInterval = 30 {
        didSet {
            if checkInterval < 1 { checkInterval = 1; return }
            guard active, checkInterval != oldValue else { return }
            if intervalManual { profile.manualInterval = checkInterval }
            nextRoutine = lastCheck.addingTimeInterval(checkInterval)
        }
    }
    /// Abstand von Hand gesetzt (sonst Standard je Modus; das Modell darf ihn dann in Wartephasen verlängern).
    var intervalManual = false {
        didSet {
            guard active, intervalManual != oldValue else { return }
            if intervalManual { profile.manualInterval = checkInterval }
            else { profile.manualInterval = nil; checkInterval = profile.defaultInterval(chattiness) }
        }
    }

    /// Sprechen über die App (wartet auf eine freie Gelegenheit). `urgent` = Sicherheit, sofort.
    @ObservationIgnored var speak: ((String, _ urgent: Bool) async -> Void)?

    @ObservationIgnored private var frameSource: CopilotFrameSource?
    @ObservationIgnored private var eye: SceneEye?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var lastCheck = Date()
    @ObservationIgnored private var nextRoutine = Date()
    @ObservationIgnored private var lastSpoke = Date.distantPast
    @ObservationIgnored private var observations: [String] = []
    @ObservationIgnored private var hints: [(level: Int, text: String)] = []
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var stuckReported = false
    /// Das gerade Hingehaltene wurde schon kommentiert (zurückgesetzt, wenn die Hände weg sind).
    @ObservationIgnored private var shownHandled = false
    /// Messwert-Wache: Zielwert auf einer Anzeige, die das lokale Auge abliest.
    @ObservationIgnored private var watch: (label: String, target: Double, unit: String, since: Date, warned: Bool)?
    static let shownReason = "Der Nutzer hält dir aktiv etwas in die Kamera hin"
    /// Gesehener Fehler, der noch nicht (oder schon) angesprochen wurde – für Selbstkorrektur und Denkanstoß-Leiter.
    @ObservationIgnored private var pendingIssue: (since: Date, recheckAt: Date, hinted: Bool)?

    /// Kosten grob: Bildanzahl und Token (für die Anzeige).
    var usageText: String {
        "\(looks) Blick\(looks == 1 ? "" : "e") · \(tokensIn / 1000)k / \(tokensOut / 1000)k Token"
    }

    /// Wurde in letzter Zeit eine Person im Kamerabild gesehen? (Anwesenheit sperrt dann nicht.)
    func personSeen(within seconds: TimeInterval) -> Bool {
        guard active, let eye, !eye.isScreen else { return false }
        return Date().timeIntervalSince(eye.snapshot.personAt) < seconds
    }

    // MARK: Start / Stopp

    func start(profile: CopilotProfile, goal: String, source: CopilotSourceChoice) async throws {
        stop(silently: true)
        guard CopilotBrain.backend != nil else { throw CopilotBrain.BrainError.noBackend }
        let src: CopilotFrameSource
        switch source {
        case .camera(let id): src = CopilotCamera(deviceID: id)
        #if os(macOS)
        case .screen: src = CopilotScreen(windowID: nil)
        case .window(let id, _): src = CopilotScreen(windowID: id)
        #else
        case .screen, .window: throw CopilotSourceError.screenDenied
        #endif
        }
        let eye = SceneEye(isScreen: source.isScreen)
        src.onFrame = { [eye] image in eye.feed(image) }
        try await src.start()
        self.frameSource = src
        self.eye = eye
        self.profile = profile
        self.chattiness = CopilotChattiness.saved(for: profile)
        if let manual = profile.manualInterval { intervalManual = true; checkInterval = manual }
        else { intervalManual = false; checkInterval = profile.defaultInterval(chattiness) }
        autoNextStep = ""; manualNextStep = nil; stepsManual = false; watchManual = false
        offeredTimer = nil; offeredLabels = []; recipe = nil
        tuning = CopilotTuning.saved(for: profile)
        self.goal = goal
        self.source = source
        source.save(for: profile.id)
        steps = []; stepIndex = 0; looks = 0; tokensIn = 0; tokensOut = 0
        observations = []; hints = []; pendingIssue = nil; stuckReported = false; watch = nil; watchText = ""
        lastObservation = ""; lastSaid = ""
        startedAt = Date(); lastCheck = Date(); lastSpoke = .distantPast
        // Erster Blick nach kurzer Eingewöhnung (Schrittliste, Überblick)
        nextRoutine = Date().addingTimeInterval(min(4, checkInterval))
        status = "Schaut zu"
        active = true
        loop = Task { [weak self] in await self?.run() }
    }

    /// Beendet das Mitschauen. Liefert einen kurzen Abschluss-Satz.
    @discardableResult
    func stop(silently: Bool = false) -> String {
        guard active || frameSource != nil else { return "" }
        loop?.cancel(); loop = nil
        frameSource?.stop(); frameSource = nil
        eye = nil
        active = false
        looking = false
        preview = nil
        status = ""
        let minutes = Int(Date().timeIntervalSince(startedAt) / 60)
        return "Okay, ich schaue nicht mehr zu." + (minutes >= 2 ? " Wir waren \(minutes) Minuten dabei." : "")
    }

    // MARK: Schleife

    private func run() async {
        var lastPreview = Date.distantPast
        while !Task.isCancelled, active, let eye {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, active else { return }
            let s = eye.snapshot
            let now = Date()
            if now.timeIntervalSince(lastPreview) >= 1, let f = s.frame { preview = f; lastPreview = now }
            #if os(macOS)
            if let screen = frameSource as? CopilotScreen { status = screen.pausedReason.map { "Pausiert: \($0)" } ?? "Schaut zu" }
            #endif
            if autoStopIfAbandoned(s, now: now) { return }
            checkWatch(s, now: now)
            guard !inFlight, let reason = keyMoment(s, now: now) else { continue }
            Task { _ = await self.look(reason: reason) }
        }
    }

    /// Niemand mehr da → von selbst aufhören (Kamera: 5 Min ohne Person, Bildschirm: 10 Min ohne Eingabe).
    private func autoStopIfAbandoned(_ s: SceneEye.Snapshot, now: Date) -> Bool {
        let quiet = tuning.autoStopMinutes.map { $0 * 60 } ?? (source.isScreen ? 600.0 : 300.0)
        let last = max(source.isScreen ? s.activeAt : s.personAt, startedAt)
        guard now.timeIntervalSince(last) > quiet else { return false }
        let text = stop(silently: true)
        let reply = source.isScreen ? "Du warst eine Weile nicht am Rechner – ich habe aufgehört zuzuschauen."
                                    : "Ich sehe schon länger niemanden – ich habe aufgehört zuzuschauen."
        Task { await speak?(reply, false) }
        _ = text
        return true
    }

    /// Ist jetzt ein Schlüsselmoment? Liefert den Anlass (fürs Modell) oder nil.
    private func keyMoment(_ s: SceneEye.Snapshot, now: Date) -> String? {
        guard s.frame != nil else { return nil }
        let since = now.timeIntervalSince(lastCheck)
        let calm = now.timeIntervalSince(s.activeAt)
        if stuckReported, calm < 2 { stuckReported = false }
        // Etwas wird aktiv in die Kamera gehalten → sofort hinschauen (nicht auf den Mindestabstand warten)
        if !source.isScreen {
            if now.timeIntervalSince(s.handsAt) > 1.5 { shownHandled = false }
            if !shownHandled, s.heldSteady >= 0.8, s.change > 0.06, since >= 3 {
                shownHandled = true
                return Self.shownReason
            }
        }
        // Messwert-Wache, aber die Anzeige lässt sich lokal nicht ablesen → das Modell öfter draufschauen lassen
        if let w = watch, since >= 5, now.timeIntervalSince(s.readingAt) > 6, now.timeIntervalSince(w.since) > 4 {
            return "Messwert-Wache: Ziel \(Self.number(w.target)) \(w.unit) \(w.label) – lies die Anzeige ab; ist das Ziel erreicht oder fast erreicht, sag es sofort"
        }
        let minGap = max(1, min(chattiness.minInterval(profile), checkInterval))
        guard since >= minGap || now >= nextRoutine && since >= min(3, checkInterval) else { return nil }
        if s.activitySinceCheck, calm >= effSettle, s.change > 0.03 {
            return source.isScreen ? "Eingabepause nach Aktivität – etwas ist vermutlich fertig" : "Aktivität hat aufgehört – Schritt vermutlich fertig"
        }
        if s.change > 0.12, calm >= 1 { return "Das Bild hat sich deutlich verändert" }
        if let p = pendingIssue, now >= p.recheckAt { return "Nachsehen, ob der zuvor gesehene Fehler noch da ist" }
        if effStuck > 0, !stuckReported, calm >= effStuck, since >= effStuck,
           source.isScreen || now.timeIntervalSince(s.personAt) < 10 {
            stuckReported = true
            return "Schon lange keine Bewegung/Eingabe, aber die Person ist da – vielleicht festgefahren"
        }
        if now >= nextRoutine {
            // Routineblick nur, wenn sich überhaupt etwas getan hat – sonst nur Zeit verschieben
            if s.change < (intervalManual ? 0.004 : 0.008), !s.activitySinceCheck, looks > 0, chattiness != .commentator || source.isScreen {
                nextRoutine = now.addingTimeInterval(checkInterval)
                return nil
            }
            return looks == 0 ? "Erster Blick – verschaff dir einen Überblick" : "Routineblick"
        }
        return nil
    }

    // MARK: Blick

    /// Frage des Nutzers zum Gesehenen („ist das richtig?“, „und jetzt?“). Liefert die Antwort zum Vorlesen.
    func ask(_ question: String) async -> String {
        for _ in 0..<60 where inFlight { try? await Task.sleep(for: .milliseconds(250)) }
        return await look(reason: "Der Nutzer fragt etwas", question: question)
            ?? "Ich kann gerade nichts erkennen – halt es mir mal etwas näher hin."
    }

    /// Ein Blick: Bild aufbereiten, Modell fragen, Takt-Regeln anwenden. Bei einer Frage kommt die Antwort zurück
    /// (die App liest sie vor); sonst spricht die Sitzung selbst, wenn es etwas zu sagen gibt.
    private func look(reason: String, question: String? = nil) async -> String? {
        guard active, let eye, let frame = eye.snapshot.frame else { return nil }
        inFlight = true; looking = true
        defer { inFlight = false; looking = false }
        SwarmSignal.shared.pulse(0.35)
        let crisp = profile.crisp
        let blur = tuning.blurFaces ?? true
        guard let image = await Task.detached(priority: .userInitiated, operation: {
            SceneEye.upload(frame, crisp: crisp, blurFaces: blur)
        }).value else { return nil }
        eye.markChecked()
        lastCheck = Date()
        nextRoutine = lastCheck.addingTimeInterval(checkInterval)

        var context = CopilotBrain.Context(
            profile: profile, goal: goal, isScreen: source.isScreen, steps: steps, stepIndex: stepIndex,
            observations: observations, hints: hints, minutes: Int(Date().timeIntervalSince(startedAt) / 60),
            reason: reason, question: question, verifying: nil, chattiness: chattiness, shown: reason == Self.shownReason,
            userSet: userSetNotes)
        do {
            let strong = question != nil && effVerify
            var (v, i, o) = try await CopilotBrain.look(context, imageBase64: image, strong: strong)
            tokensIn += i; tokensOut += o; looks += 1
            // Fehler beim schnellen Blick → mit dem starken Modell nachprüfen, bevor etwas gesagt wird
            if effVerify, !strong, v.issue_kind == "error", v.issue_confidence >= 0.6 {
                context.verifying = v.issue_where + (v.say.isEmpty ? "" : " – \(v.say)")
                let (v2, i2, o2) = try await CopilotBrain.look(context, imageBase64: image, strong: true)
                tokensIn += i2; tokensOut += o2; looks += 1
                v = v2
            }
            guard active else { return nil }
            apply(v)
            if question != nil || reason == Self.shownReason {
                let text = v.say.isEmpty ? (v.observation.isEmpty ? nil : v.observation) : v.say
                if let text { noteSpoken(text, level: v.hint_level) }
                if question == nil, let text {
                    // Hingehalten: Antwort kommt von selbst (wie auf eine Frage, ohne Abkühlzeit)
                    await speak?(text, false)
                    return nil
                }
                return text
            }
            if let (text, urgent) = decide(v) {
                noteSpoken(text, level: v.hint_level)
                await speak?(text, urgent)
            }
            await offerTimer(v)
        } catch {
            status = error.localizedDescription
            if case CopilotBrain.BrainError.noBackend = error {
                let reply = stop(silently: true)
                await speak?(error.localizedDescription + " " + reply, false)
            }
        }
        return nil
    }

    /// Lokal abgelesene Anzeige mit dem Ziel vergleichen: kurz vorher „gleich“, am Ziel sofort „Stopp“ – ohne Modell, ohne Verzögerung.
    private func checkWatch(_ s: SceneEye.Snapshot, now: Date) {
        guard let w = watch, let value = s.reading, now.timeIntervalSince(s.readingAt) < 1.5 else {
            if watch == nil { watchText = "" }
            return
        }
        watchText = "\(w.label): \(Self.number(value)) / \(Self.number(w.target)) \(w.unit)"
        guard w.target > 0, value > 0 else { return }
        if value >= w.target * 0.995 {
            let over = value > w.target * 1.06 ? " – schon etwas drüber" : ""
            watch = nil; watchManual = false
            eye?.watch(unit: nil)
            Task { await speak?("Stopp, \(Self.number(w.target)) \(Self.unitWord(w.unit))\(over)!", true) }
            lastSpoke = now
            // Kurz danach schauen, damit der nächste Schritt kommt
            nextRoutine = now.addingTimeInterval(4)
        } else if !w.warned, value >= w.target * 0.85, w.target - value >= 5 {
            watch?.warned = true
            Task { await speak?("Gleich da.", false) }
        }
    }

    static func number(_ v: Double) -> String {
        v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
    }

    static func unitWord(_ u: String) -> String {
        switch u { case "g": "Gramm"; case "kg": "Kilo"; case "ml": "Milliliter"; case "l": "Liter"; case "°C": "Grad"; default: u }
    }

    private func apply(_ v: CopilotVerdict) {
        if !v.steps.isEmpty, !stepsManual { steps = v.steps }
        // Messwert-Wache setzen/beenden (nur Kamera; eine vom Nutzer gesetzte bleibt)
        if watchManual {
        } else if !source.isScreen, v.watch_target > 0, !v.watch_unit.isEmpty {
            if watch?.target != v.watch_target || watch?.unit != v.watch_unit {
                watch = (v.watch_label, v.watch_target, v.watch_unit, Date(), false)
                eye?.watch(unit: v.watch_unit)
            }
        } else if watch != nil, v.watch_target <= 0 {
            watch = nil
            eye?.watch(unit: nil)
            watchText = ""
        }
        if v.step_index >= 0 {
            // Nie mehr als einen Schritt pro Blick weiter – so geht kein Schritt (z. B. Abkühlzeit) unbemerkt unter
            let newIndex = min(v.step_index, max(0, steps.count), stepIndex + 1)
            // Ein von Hand festgelegter nächster Schritt gilt, bis es zum nächsten Schritt weitergeht
            if newIndex > stepIndex || v.step_done { manualNextStep = nil }
            stepIndex = newIndex
        } else if v.step_done { manualNextStep = nil }
        if !v.observation.isEmpty {
            lastObservation = v.observation
            observations.append(v.observation)
            if observations.count > 6 { observations.removeFirst() }
        }
        if !v.next_step.isEmpty { autoNextStep = v.next_step }
        else if stepIndex < steps.count { autoNextStep = steps[stepIndex] }
        // Takt der Blicke: eigener Abstand gilt fest; beim Standard darf das Modell in Wartephasen verlängern (Teig geht)
        if intervalManual {
            nextRoutine = lastCheck.addingTimeInterval(checkInterval)
        } else {
            let wish = TimeInterval(max(1, min(900, v.next_check_s)))
            nextRoutine = lastCheck.addingTimeInterval(wish > checkInterval * 2 ? wish : checkInterval)
        }
    }

    // MARK: Timer für Wartezeiten

    /// Wartezeit erkannt (Abkühlen, Gehen lassen …) → einmal einen Timer anbieten. Antwort „ja“ stellt ihn (AppModel).
    private func offerTimer(_ v: CopilotVerdict) async {
        guard v.timer_minutes > 0, v.timer_minutes <= 600 else { return }
        let label = v.timer_label.isEmpty ? "Wartezeit" : v.timer_label
        let key = label.lowercased() + "\(v.timer_minutes)"
        guard !offeredLabels.contains(key) else { return }
        offeredLabels.insert(key)
        offeredTimer = (v.timer_minutes, label)
        let text = "\(label): \(v.timer_minutes) Minuten. Soll ich dir einen Timer stellen?"
        lastSpoke = Date()
        await speak?(text, false)
    }

    /// Angebotenen Timer annehmen oder verwerfen. Liefert das Angebot zum Stellen.
    func takeOfferedTimer() -> (minutes: Int, label: String)? {
        defer { offeredTimer = nil }
        return offeredTimer
    }

    // MARK: Von Hand überschreiben

    var effSettle: TimeInterval { tuning.settle ?? chattiness.settle(profile) }
    var effCooldown: TimeInterval { tuning.cooldown ?? chattiness.cooldown(profile) }
    var effSelfCorrection: TimeInterval { tuning.selfCorrection ?? profile.selfCorrection }
    var effVerify: Bool { tuning.verifyErrors ?? profile.verifyErrors }
    var effStuck: TimeInterval { tuning.stuck ?? profile.stuck }

    /// Schritte von Hand setzen (Reihenfolge, Text, hinzufügen, löschen) – das Modell übernimmt sie.
    func setSteps(_ list: [String]) {
        steps = list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        stepsManual = true
        stepIndex = min(stepIndex, steps.count)
    }

    /// Aktuellen Schritt von Hand setzen („da bin ich gerade“).
    func setCurrentStep(_ i: Int) {
        stepIndex = max(0, min(i, steps.count))
        manualNextStep = nil
        autoNextStep = stepIndex < steps.count ? steps[stepIndex] : ""
    }

    /// Schritte wieder dem Modell überlassen.
    func releaseSteps() { stepsManual = false; recipe = nil }

    /// Rezept-Link laden und exakt übernehmen (Schritte wörtlich, Zutaten als feste Vorgabe fürs Modell).
    func loadRecipe(_ url: URL) async throws -> CopilotRecipe {
        let r = try await CopilotRecipe.load(url)
        recipe = r
        if !r.title.isEmpty { goal = r.title }
        setSteps(r.steps)
        setCurrentStep(0)
        return r
    }

    /// Messwert-Wache von Hand (z. B. „Mehl, 250 g“). Bleibt, bis sie erreicht oder gelöscht ist.
    func setWatch(label: String, target: Double, unit: String) {
        guard target > 0, !unit.isEmpty, !source.isScreen else { return }
        watch = (label, target, unit, Date(), false)
        watchManual = true
        eye?.watch(unit: unit)
        watchText = "\(label): – / \(Self.number(target)) \(unit)"
    }

    func clearWatch() {
        watch = nil; watchManual = false
        eye?.watch(unit: nil)
        watchText = ""
    }

    var watchTarget: (label: String, target: Double, unit: String)? { watch.map { ($0.label, $0.target, $0.unit) } }

    /// Hinweise ans Modell, was der Nutzer selbst festgelegt hat.
    private var userSetNotes: [String] {
        var n: [String] = []
        if let r = recipe { n.append(r.promptNote) }
        if stepsManual { n.append("Die Schrittliste ist festgelegt\(recipe != nil ? " (wörtlich aus dem Rezept)" : " (vom Nutzer)") – gib in `steps` nichts zurück, ändere sie nicht.") }
        if let m = manualNextStep { n.append("Nächster Schritt laut Nutzer: „\(m)“.") }
        if watchManual, let w = watch { n.append("Messwert-Wache vom Nutzer: \(w.label) \(Self.number(w.target)) \(w.unit).") }
        if let x = tuning.extraInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !x.isEmpty { n.append("Anweisung des Nutzers: \(x)") }
        return n
    }

    /// Takt: Soll OSKAR das jetzt sagen? Liefert Text und ob es dringend ist.
    private func decide(_ v: CopilotVerdict) -> (String, Bool)? {
        let now = Date()
        let say = v.say.trimmingCharacters(in: .whitespacesAndNewlines)
        let cooldown = effCooldown
        let cooled = now.timeIntervalSince(lastSpoke) >= cooldown
        switch v.issue_kind {
        case "safety" where v.issue_confidence >= 0.5:
            return say.isEmpty ? nil : (say, true)
        case "error" where v.issue_confidence >= 0.75:
            guard !say.isEmpty, chattiness != .onAsk else { return nil }
            guard effSelfCorrection > 0 else { return cooled ? (say, false) : nil }
            // Selbstkorrektur abwarten: erst ansprechen, wenn der Fehler beim Nachsehen noch da ist
            guard let p = pendingIssue else {
                pendingIssue = (now, now.addingTimeInterval(effSelfCorrection), false)
                return nil
            }
            if !p.hinted, now.timeIntervalSince(p.since) >= effSelfCorrection * 0.8 {
                pendingIssue = (p.since, now.addingTimeInterval(40), true)
                return (say, false)
            }
            if p.hinted, now.timeIntervalSince(lastSpoke) >= max(cooldown, 40) {
                pendingIssue = (p.since, now.addingTimeInterval(40), true)
                return (say, false) // nächste Stufe der Leiter
            }
            return nil
        default:
            pendingIssue = nil
        }
        guard !say.isEmpty, cooled, chattiness != .onAsk else { return nil }
        if v.issue_kind == "stuck", v.issue_confidence >= 0.6 { return (say, false) }
        switch chattiness {
        case .onAsk, .reserved: return nil
        case .accompanying:
            if v.step_done { return (say, false) }
            // Sonst nur, wenn das Modell es ausdrücklich für wert hält – seltener
            return now.timeIntervalSince(lastSpoke) >= cooldown * 2 ? (say, false) : nil
        case .commentator:
            return (say, false)
        }
    }

    private func noteSpoken(_ text: String, level: Int) {
        lastSaid = text
        lastSpoke = Date()
        if level > 0 {
            hints.append((level, EmotionText(text).plain))
            if hints.count > 6 { hints.removeFirst() }
        }
    }

    // MARK: Sprache erkennen

    /// „Begleite mich bei den Hausaufgaben“, „schau mir beim Backen zu“, „schau auf meinen Bildschirm“ …
    static func matchStart(_ text: String) -> (profile: CopilotProfile, goal: String, screen: Bool)? {
        let t = text.lowercased()
        let starts = t.range(of: #"\b(begleite? mich|schau(e)? (mir )?(mal )?(beim|bei|zu|mit|auf (meinen|den) bildschirm)|guck (mir )?(beim|bei|zu|mit|auf (meinen|den) bildschirm)|(schau|guck)e? (mir |mal )*(bei|beim)\b.*\b(mit|zu)\b|mitschauen|schau mit\b|watch me|watch my screen)"#,
                             options: .regularExpression) != nil
        guard starts else { return nil }
        let screen = t.range(of: #"bildschirm|monitor|screen|am mac|am rechner|am computer|programmier|code|excel|tabelle"#, options: .regularExpression) != nil
        let profile: CopilotProfile
        if t.range(of: #"hausaufgab|aufgabe|lern|mathe|rechn|übung|homework|vokabel|klausur"#, options: .regularExpression) != nil { profile = .homework }
        else if t.range(of: #"back|koch|kuchen|rezept|teig|pizza|brot|plätzchen|essen|bake|cook"#, options: .regularExpression) != nil { profile = .baking }
        else { profile = .free }
        // Ziel = was nach „beim/bei“ kommt („beim Zimtschnecken-Backen“)
        var goal = ""
        if let r = text.range(of: #"(?i)\b(beim|bei der|bei den|bei|mit)\s+(.+?)(\s+zu)?[.!?]*$"#, options: .regularExpression) {
            goal = String(text[r])
                .replacingOccurrences(of: #"(?i)^(beim|bei der|bei den|bei|mit)\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s+(und\s+)?(zu|mit)(zu)?(schauen|gucken)?(\s+und\s+(zu|mit)(zu)?(schauen|gucken))?[.!?]*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        }
        return (profile, goal, screen)
    }

    /// „Kommentier mehr“ → +1, „sei ruhiger“ → −1, „nur wenn ich frage“ → ganz leise, „kommentier alles“ → Kommentator.
    static func matchChattiness(_ text: String, current: CopilotChattiness) -> CopilotChattiness? {
        let t = text.lowercased()
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if has(#"nur (noch )?(wenn|auf) (ich )?frage|sag nur was,? wenn ich frage|nur auf frage"#) { return .onAsk }
        if has(#"kommentier\w* (alles|jeden schritt)|kommentator|bestätig\w* jeden schritt"#) { return .commentator }
        if has(#"(kommentier|sag|red|sprich)\w* (ruhig |gerne )?mehr|mehr kommentare|gesprächiger|öfter was sagen"#) {
            return CopilotChattiness(rawValue: min(3, current.rawValue + 1))
        }
        if has(#"(sei|bitte) (etwas |mal |doch |ein bisschen )*(ruhiger|leiser|stiller)|weniger kommentare|(kommentier|sag|red)\w* weniger|nicht so viel (reden|kommentieren)"#) {
            return CopilotChattiness(rawValue: max(0, current.rawValue - 1))
        }
        return nil
    }

    static func matchesStop(_ text: String) -> Bool {
        text.lowercased().range(of: #"(hör|hoer) (auf|mal auf) (zu ?zu ?schauen|zuzugucken|mitzuschauen)|aufhören,? (zu|mit)zu(schauen|gucken)|nicht mehr (zu|mit)schauen|mitschauen (aus|beenden|stopp)|stopp? (das )?mitschauen|stop watching"#,
                                options: .regularExpression) != nil
    }

    /// Bezieht sich die Frage auf das, was OSKAR gerade sieht?
    static func isLookRequest(_ text: String) -> Bool {
        text.lowercased().range(of: #"\b(schau|guck|sieh|siehst|stimmt (das|so)|ist (das|es) (so )?(richtig|falsch|gut|okay|ok|fertig)|richtig so|passt (das|so)|fertig|und jetzt|was jetzt|wie weiter|was (kommt|mach ich) (jetzt|als nächstes|dann)|nächster schritt|tipp|hinweis|hilf mir|komm nicht weiter|hänge|wie viel .* noch|hab ich\b.*\b(schon|vergessen)|look|is this (right|correct)|what now|what'?s next)\b"#,
                                options: .regularExpression) != nil
    }
}
