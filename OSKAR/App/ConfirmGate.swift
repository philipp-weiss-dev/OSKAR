import Foundation
import Observation
#if os(macOS)
import AppKit
import SwiftUI
#endif

/// Zentrale Rückfrage vor destruktiven oder unumkehrbaren Aktionen.
/// Jedes Werkzeug läuft durch `ToolBox.run`, das vorher `Safety` fragt – egal welches Gehirn (Claude, KIT, lokal)
/// die Aktion auslöst. Das Modell kann die Rückfrage also nicht umgehen.
/// Gezeigt wird vorab, was genau passieren würde (`ActionPreview`), der Schwarm formt das passende Zeichen.
/// Mac: schwebendes Fenster (sichtbar, auch wenn OSKAR gerade andere Apps bedient) – bewusst kein `runModal`:
/// eine verschachtelte Ereignisschleife mitten in einem Swift-Task bringt die App später zum Absturz.
/// iPhone/iPad: Überlagerung in der Hauptansicht (`ActionPreviewOverlay`).
@MainActor
@Observable
final class ConfirmGate {
    static let shared = ConfirmGate()

    /// Offene Vorschau (Fenster bzw. Überlagerung zeigen sie).
    private(set) var current: ActionPreview?
    /// Offene Frage als Text (nur iOS – auf dem Mac gibt es dafür das eigene Fenster).
    private(set) var pending: String?
    /// Zusätzlich „Selbst ansehen“ anbieten (Browser).
    private(set) var offerBrowser = false
    /// Hört OSKAR gerade auf eine gesprochene Antwort?
    private(set) var hearing = false
    /// Kurzer Hinweis zur gesprochenen Antwort („nicht eindeutig …“).
    private(set) var voiceNote: String?

    /// Erklärung des Skripts, sobald der Nutzer auf „?“ geklickt hat.
    private(set) var explainer: ScriptExplainer?
    /// Bedenkzeit dieser Frage in Sekunden.
    private(set) var patience = ConfirmGate.timeout

    /// Letzte Rückfrage blieb unbeantwortet (statt ausdrücklich abgelehnt).
    private(set) var lastTimedOut = false
    /// Letzte Rückfrage wurde mit „anders …“ beantwortet: der Wortlaut (leer = nicht gesagt, was). Sonst nil.
    private(set) var lastChangeRequest: String?

    @ObservationIgnored private var continuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var shownAt = Date.distantPast
    /// Stimme bei dieser Frage abgewiesen (niemand Vertrautes) – nur noch Klick.
    @ObservationIgnored private var voiceBlocked = false

    /// Ohne Antwort gilt nach dieser Zeit: nicht erlaubt.
    static let timeout: Double = 90
    /// Wer sich ein Skript erklären lässt, braucht Zeit zum Lesen.
    static let readingTime: Double = 600
    /// So lange nach dem Erscheinen zählt ein Klick auf „Erlauben“ nicht – das Fenster könnte unter dem Mauszeiger aufgehen.
    static let armDelay: Double = 0.6

    private enum Outcome { case allowed, denied, timedOut, cancelled, change(String) }

    // MARK: Fragen

    /// Fragt den Nutzer. Liefert nur bei ausdrücklichem „Erlauben“ true.
    /// Nach einem Nein `denial(_:)` ans Modell geben – sonst ginge ein „anders …“ verloren.
    /// Wo ein Änderungswunsch niemandem hilft, `offersChange: false`: dann wird er gar nicht erst angeboten.
    func ask(_ question: String, offerBrowser: Bool = false, offersChange: Bool = true) async -> Bool {
        var preview = ActionPreview.make(question: question)
        preview.offersChange = offersChange
        return await present(preview, question: question, offerBrowser: offerBrowser)
    }

    /// Wie oben, mit den echten Werkzeug-Parametern: Empfänger und voller Text statt der gekürzten Frage.
    /// `recipientResolved` nur setzen, wenn OSKAR den Empfänger selbst nachgeschlagen hat (nicht, weil das Modell es sagt).
    func ask(_ question: String, tool: String, input: JSON, recipientResolved: Bool = false) async -> Bool {
        await present(.make(question: question, tool: tool, input: input, recipientResolved: recipientResolved), question: question, offerBrowser: false)
    }

    private func present(_ preview: ActionPreview, question: String, offerBrowser: Bool) async -> Bool {
        SpotifyService.log("Rückfrage: \(question)")
        lastTimedOut = false
        lastChangeRequest = nil
        #if DEBUG
        // Testläufe („-oskarTestDeny YES“) fragen niemanden und verändern nichts
        if UserDefaults.standard.bool(forKey: "oskarTestDeny") { print("TESTFRAGE \(question)"); return false }
        #endif
        // Schon eine Frage offen → sicherheitshalber nein
        guard current == nil, continuation == nil, !Task.isCancelled else { return false }
        let id = preview.id
        let ok = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                continuation = c
                open(preview, question: question, offerBrowser: offerBrowser)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.cancelled, id: id) }
        }
        return ok && !Task.isCancelled
    }

    private func open(_ preview: ActionPreview, question: String, offerBrowser: Bool) {
        self.offerBrowser = offerBrowser
        voiceBlocked = false
        voiceNote = nil
        shownAt = Date()
        current = preview
        patience = Self.timeout
        showFigure(preview.kind)
        #if os(macOS)
        openPanel(preview)
        #else
        pending = question
        #endif
        startTimer(preview.id, seconds: Self.timeout)
    }

    private func startTimer(_ id: UUID, seconds: Double) {
        patience = seconds
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish(.timedOut, id: id)
        }
    }

    /// „?“: Skript erklären lassen, nochmal: Erklärung schließen. Beantwortet die Frage nicht; ab jetzt läuft die längere Bedenkzeit.
    func clickExplain(_ id: UUID) {
        guard let preview = current, preview.id == id, preview.explainable else { return }
        if let e = explainer {
            e.cancel()
            explainer = nil
        } else {
            let e = ScriptExplainer(script: preview.body, ask: ScriptExplainer.model())
            explainer = e
            e.start()
            startTimer(id, seconds: Self.readingTime)
            showFigure(preview.kind)
        }
        #if os(macOS)
        panel?.grow(explainer != nil)
        #endif
    }

    // MARK: Antworten

    /// Antwort auf die offene Frage. Ohne offene Frage wirkungslos.
    func answer(_ ok: Bool) {
        guard let id = current?.id else { return }
        finish(ok ? .allowed : .denied, id: id)
    }

    /// Klick auf „Erlauben“ in der Vorschau – gilt nur für genau diese Frage und erst nach kurzer Zeit.
    func clickAllow(_ id: UUID) {
        guard Date().timeIntervalSince(shownAt) >= Self.armDelay else { return }
        finish(.allowed, id: id)
    }

    /// „Immer erlauben“: nur, was diese Vorschau selbst angeboten hat.
    func clickAlways(_ id: UUID, _ rule: AllowRules.Rule) {
        guard let preview = current, preview.id == id, preview.always.contains(rule),
              Date().timeIntervalSince(shownAt) >= Self.armDelay else { return }
        AllowRules.add(rule)
        finish(.allowed, id: id)
    }

    func clickDeny(_ id: UUID) { finish(.denied, id: id) }

    /// „Anders …“: lehnt ab und merkt sich den Wunsch für `denial(_:)`.
    func clickChange(_ id: UUID, _ wish: String) {
        finish(.change(wish.trimmingCharacters(in: .whitespacesAndNewlines)), id: id)
    }

    /// „Selbst ansehen“: ablehnen und OSKARs Browser zeigen.
    func clickBrowser(_ id: UUID) {
        guard current?.id == id else { return }
        finish(.denied, id: id, toBrowser: true)
        OskarBrowser.shared.showSheet = true
    }

    /// Einziger Ausgang – schließt alles und setzt den wartenden Aufruf genau einmal fort.
    private func finish(_ outcome: Outcome, id: UUID, toBrowser: Bool = false) {
        guard current?.id == id, let c = continuation else { return }
        continuation = nil
        timer?.cancel()
        timer = nil
        explainer?.cancel()
        explainer = nil
        current = nil
        pending = nil
        offerBrowser = false
        voiceNote = nil
        var ok = false
        let said: String
        switch outcome {
        case .allowed: ok = true; said = "erlaubt"
        case .denied: said = "abgelehnt"
        case .timedOut: lastTimedOut = true; said = "keine Antwort"
        case .cancelled: said = "abgebrochen"
        case .change(let wish): lastChangeRequest = wish; said = "anders gewünscht"
        }
        SwarmSignal.shared.clearFigure()
        #if os(macOS)
        closePanel(allowed: ok, toBrowser: toBrowser)
        #endif
        SpotifyService.log("Rückfrage beantwortet: \(said)")
        c.resume(returning: ok)
    }

    /// Was das Modell nach einem Nein erfährt. Direkt nach `ask` aufrufen.
    func denial(_ question: String) -> String {
        let what = question.prefix(120)
        if lastTimedOut {
            return "Nicht ausgeführt: Auf die Rückfrage („\(what)“) kam keine Antwort. Versuche es nicht auf anderem Weg. Sag dem Nutzer in einem Satz, was noch fehlt (z. B. „Die Nachricht an Clemens steht im Feld, ich habe auf deine Bestätigung zum Senden gewartet.“)."
        }
        if let wish = lastChangeRequest {
            guard !wish.isEmpty else {
                return "Nicht ausgeführt: Der Nutzer möchte es anders haben (\(what)), hat aber nicht gesagt, wie. Frag ihn in einem kurzen Satz danach und führe bis dahin nichts aus."
            }
            return "Nicht ausgeführt: Der Nutzer möchte es anders haben (\(what)). Sein Wunsch, wörtlich: „\(wish.prefix(600))“. Passe die Angaben genau so an und ruf dasselbe Werkzeug erneut auf – er sieht dann wieder eine Vorschau. Ist unklar, was er meint, frag kurz nach."
        }
        return "Abgebrochen: Der Nutzer hat das nicht erlaubt (\(what)). Versuche es nicht auf anderem Weg; sag kurz, dass du es gelassen hast."
    }

    private func showFigure(_ kind: ActionPreview.Kind) {
        let hold = patience + 1
        switch kind {
        case .message: SwarmSignal.shared.show(.envelope, hold: hold)
        case .delete: SwarmSignal.shared.show(.trash, hold: hold)
        case .calendar: SwarmSignal.shared.show(.calendar, hold: hold)
        case .credentials, .payment, .script, .other: SwarmSignal.shared.show(.question, hold: hold)
        }
    }

    // MARK: Gesprochene Antwort

    /// Will die offene Frage gerade eine gesprochene Antwort hören?
    var wantsVoice: Bool {
        current != nil && !voiceBlocked && !hearing && Prefs.voiceApproval
            && SpeechOutput.shared.conversationAudio && !SpeechOutput.shared.isSpeaking
    }

    /// Hört einmal auf die Antwort. Nur aus dem laufenden Gespräch aufrufen, von der Stelle, die dort ohnehin das
    /// Mikrofon verwaltet (`AppModel.watchBargeIn`) – so gibt es nie zwei Zuhörer. Außerhalb eines Gesprächs bleibt es beim Klick.
    /// Zählt nur, was nach dem Erscheinen der Vorschau und bei schweigendem OSKAR gesagt wurde.
    func listenForAnswer(language: String) async {
        guard wantsVoice, let preview = current else { return }
        let id = preview.id
        // Nachhall der eigenen Stimme abwarten; spricht OSKAR (wieder), zurück an den Aufrufer
        for _ in 0..<7 {
            try? await Task.sleep(for: .milliseconds(100))
            guard current?.id == id, !Task.isCancelled, !SpeechOutput.shared.isSpeaking, !SpeechInput.shared.isHearing else { return }
        }
        let input = SpeechInput.shared
        let saved = (input.onPartial, input.onLikelyComplete, input.onBackchannelMoment, input.onWordSearch)
        // Eine Antwort auf die Rückfrage ist keine neue Anfrage: nichts vorausdenken, nichts dazwischenbrummen
        input.onPartial = nil; input.onLikelyComplete = nil; input.onBackchannelMoment = nil; input.onWordSearch = nil
        hearing = true
        var spoiled = false
        // Frage beantwortet, Gespräch beendet oder OSKAR spricht → sofort aufhören und Gehörtes verwerfen.
        // Läuft bis zum Ende des Zuhörens weiter: beim Start der Erkennung greift ein einzelnes `cancel` noch nicht.
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                if self.current?.id != id || SpeechOutput.shared.isSpeaking || !SpeechOutput.shared.conversationAudio { spoiled = true }
                if spoiled, input.isHearing { input.cancel() }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        // bargeIn: kein Aufgeben nach 8 s, Schwarm behält sein Zeichen. Längere Pause als sonst, damit „ja … warte“ ganz ankommt.
        let heard = try? await input.listen(language: language, silence: 2.6, bargeIn: true)
        monitor.cancel()
        hearing = false
        (input.onPartial, input.onLikelyComplete, input.onBackchannelMoment, input.onWordSearch) = saved
        guard let heard, !spoiled, current?.id == id, !SpeechOutput.shared.isSpeaking else { return }
        await take(SpokenAnswer.classify(heard), for: preview)
    }

    private func take(_ said: SpokenAnswer, for preview: ActionPreview) async {
        switch said {
        case .deny:
            finish(.denied, id: preview.id)
        case .unclear:
            voiceNote = "Nicht eindeutig verstanden – es ist noch nichts passiert."
        case .allow:
            guard preview.voiceMayAllow else {
                voiceNote = "Das geht nur per Klick."
                return
            }
            guard await trusted(preview.id) else { return }
            finish(.allowed, id: preview.id)
        case .change where !preview.offersChange:
            finish(.denied, id: preview.id) // hier gibt es nichts zu ändern: schlicht nein
        case .change(let wish):
            // Der Wortlaut geht ans Modell – also nur von jemandem, der mit OSKAR sprechen darf
            guard await trusted(preview.id) else { return }
            finish(.change(wish), id: preview.id)
        }
    }

    /// Hat die Anwesenheitsprüfung nichts gegen diese Stimme? Dauert sie länger (Blick in die Kamera), wird
    /// währenddessen nicht zugehört – ein „nein, doch nicht“ ginge verloren. Dann muss die Antwort noch einmal kommen.
    private func trusted(_ id: UUID) async -> Bool {
        #if os(macOS)
        let asked = Date()
        let admitted = await PresenceWatch.shared.admitVoice()
        guard current?.id == id else { return false }
        guard admitted, !PresenceWatch.shared.blocksHandsFree else {
            voiceBlocked = true
            voiceNote = "Per Stimme gerade nicht – niemand Vertrautes erkannt. Bitte klicken."
            return false
        }
        guard Date().timeIntervalSince(asked) < 0.8 else {
            voiceNote = "Erkannt. Sag es bitte noch einmal."
            return false
        }
        #endif
        return current?.id == id
    }

    // MARK: Fenster (Mac)

    #if os(macOS)
    @ObservationIgnored private var panel: ActionPreviewPanel?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var attention: Int?

    private func openPanel(_ preview: ActionPreview) {
        // Die App, die OSKAR gerade bedient, danach wieder nach vorne holen –
        // sonst landen folgende Tastendrücke in OSKAR statt in der Ziel-App.
        previousApp = NSWorkspace.shared.frontmostApplication
        let id = preview.id
        let p = ActionPreviewPanel(preview: preview) { [weak self] in self?.finish(.denied, id: id) }
        panel = p
        p.present()
        SwarmOverlay.shared.ask(near: p.frame)
        NSSound(named: "Glass")?.play() // hörbar, falls man gerade nicht hinschaut (Sprachbedienung)
        attention = NSApp.requestUserAttention(.criticalRequest)
    }

    private func closePanel(allowed: Bool, toBrowser: Bool) {
        panel?.dismiss()
        panel = nil
        SwarmOverlay.shared.answered()
        if let attention { NSApp.cancelUserAttentionRequest(attention) }
        attention = nil
        let previous = previousApp
        previousApp = nil
        guard !toBrowser, let previous, !previous.isTerminated,
              previous.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        // Erlaubt: die Aktion zielt auf diese App. Abgelehnt: nur zurückgeben, wenn OSKAR den Fokus noch hat.
        // Ob das geklappt hat, prüft vor Tasten und Klicks erst `bringBack` – `activate()` allein ist nur eine Bitte.
        if allowed || NSApp.isActive { previous.activate() }
    }

    /// Die freigegebene App nach vorne holen und nachsehen, dass sie es wirklich ist. OSKAR ist beim schwebenden Fenster meist
    /// im Hintergrund, dann wirkt `activate()` nicht immer. Nur bei true dürfen Tasten oder Klicks folgen – sonst landen
    /// sie (samt Passwort) in der App, in die der Nutzer inzwischen geklickt hat.
    static func bringBack(_ app: NSRunningApplication) async -> Bool {
        if isFront(app) { return true }
        guard !app.isTerminated else { return false }
        app.unhide()
        app.activate()
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(100))
            if isFront(app) { return true }
        }
        // Weitere Wege (Bedienungshilfen, Launch Services); verlangt ein normales Fenster – hier zählt nur, wer vorne ist
        if await MacMessages.bringToFront(app) { return true }
        return isFront(app)
    }

    static func isFront(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }
    #endif
}
