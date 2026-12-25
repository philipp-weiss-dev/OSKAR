#if DEBUG && os(macOS)
import AVFoundation
import CoreAudio
import Foundation

/// Selbsttest (nur Debug, `OSKAR_CALL_TEST=logik|ton|modelle|gespraech`). Ruft niemanden an und schreibt nichts in den Kalender.
/// gespraech: Eine gespielte Praxis spricht mit einer Apple-Stimme; Erkennung, Modell, Kalenderprüfung und Stimme sind echt.
enum CallSelfTest {
    private static let t0 = Date()
    fileprivate static func log(_ s: String) { print("[OSKAR.Anruf] \(String(format: "%.1f", Date().timeIntervalSince(t0)))  \(s)"); fflush(stdout) }

    static func run() {
        let mode = ProcessInfo.processInfo.environment["OSKAR_CALL_TEST"] ?? ""
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1)) // erst den Start der App abwarten, sie setzt `onFinished`
            switch mode {
            case "logik": logic()
            case "ton": await sound()
            case "modelle": await models()
            default: await talk(mode)
            }
            log("fertig")
            exit(0)
        }
    }

    private static func at(_ s: String) -> Date { CallPlanner.parse(s)! }

    @MainActor private static func logic() {
        var bad = 0
        func check(_ name: String, _ ok: Bool) { if !ok { bad += 1 }; log("\(ok ? "ok    " : "FEHLER") \(name)") }
        let ev = { (t: String, a: String, b: String, all: Bool) in EventInfo(title: t, start: at(a), end: at(b), location: nil, allDay: all, calendar: "x") }
        let p = CallPlanner(busy: [ev("Kurs", "2027-01-05T10:00", "2027-01-05T11:30", false), ev("Lunch", "2027-01-05T12:00", "2027-01-05T13:00", false),
                                   ev("Urlaub", "2027-01-07T00:00", "2027-01-09T00:00", true), ev("Geburtstag Anna", "2027-01-11T00:00", "2027-01-12T00:00", true)]
            .compactMap(CallPlanner.busy), now: at("2027-01-04T09:07"))
        check("belegt", p.check(at("2027-01-05T10:30"), minutes: 60) == .busy)
        check("Weg davor eingerechnet", p.check(at("2027-01-05T09:00"), minutes: 60) == .busy)
        check("frei bis zum Puffer", p.check(at("2027-01-05T08:30"), minutes: 60) == .free)
        check("nach dem letzten Termin", p.check(at("2027-01-05T13:30"), minutes: 60) == .free)
        check("Urlaub belegt den Tag", p.check(at("2027-01-08T10:00"), minutes: 30) == .busy)
        check("Geburtstag nicht", p.check(at("2027-01-11T10:00"), minutes: 30) == .free)
        check("vorbei", p.check(at("2027-01-04T09:00"), minutes: 30) == .past)
        check("Tageszeile", p.line(for: at("2027-01-05"), minutes: 60) == "Dienstag, 5. Januar (2027-01-05): frei 08:00–09:30, 13:30–18:00")
        check("heute erst ab jetzt", p.line(for: at("2027-01-04"), minutes: 60).hasSuffix("frei 09:15–18:00"))
        check("nichts frei", p.line(for: at("2027-01-07"), minutes: 60).hasSuffix("nichts frei"))
        check("vorgelesen", CallPlanner.spoken(at("2027-01-05T14:30")) == "Dienstag, der 5. Januar, um 14:30 Uhr")
        log("       gesprochen: " + Pronunciation.prepare("Ich wiederhole kurz: \(CallPlanner.spoken(at("2027-01-05T14:30"))). Ist das so richtig?"))
        check("unsinniges Datum", CallPlanner.parse("2027-02-31T10:00") == nil)
        check("Sätze", CallSession.sentences("Das ist am 5. Januar bei Dr. Müller. Geht das? Ja!") == ["Das ist am 5. Januar bei Dr. Müller.", "Geht das?", "Ja!"])
        check("Notruf gesperrt", CallTool.forbidden(CallTool.dialable("112")) != nil && CallTool.forbidden(CallTool.dialable("110")) != nil)
        check("0900 gesperrt", CallTool.forbidden(CallTool.dialable("0900 123456")) != nil)
        check("116117 erlaubt", CallTool.dialable("116 117") == "116117" && CallTool.forbidden("116117") == nil)
        check("normale Nummern erlaubt", ["0721 123456", "0180", "+49 171 1234567", "09001"].filter { CallTool.digits($0).count > 6 }.allSatisfy { CallTool.forbidden(CallTool.dialable($0)) == nil })
        check("Anliegen", CallTool.cleanRequest("Ich möchte gern einen Termin vereinbaren.") == "einen Termin vereinbaren")
        check("Ansage erkannt", CallSession.isMachine("Für Rezepte drücken Sie bitte die eins.") && !CallSession.isMachine("Praxis Doktor Müller, guten Tag."))
        check("JSON mit Drumherum", (try? CallBrain.parse("```json\n{\"action\":\"bestätigt\",\"say\":\"Danke\",\"start\":\"\",\"detail\":\"\"}\n```"))?.action == .bestaetigt)
        for (t, want) in [("Ruf beim Zahnarzt Müller an und mach einen Termin", true), ("Kannst du beim Friseur anrufen und einen Termin vereinbaren", true),
                          ("Vereinbare einen Termin beim Hausarzt", true), ("Ruf Anna an", false), ("Trag einen Termin beim Zahnarzt ein", false), ("Welche Termine habe ich morgen?", false)] {
            check("„\(t)“ → \(want)", LocalTuning.wantsCall(t.lowercased()) == want)
        }
        log(bad == 0 ? "ALLE BESTANDEN" : "\(bad) FEHLER")
    }

    /// Erlaubnis zum Mithören, virtuelles Gerät und Mikrofon-Umstellung – ohne Anruf.
    @MainActor private static func sound() async {
        let cable = await CallDevices.loopback()
        log("Virtuelles Gerät ohne Mikrofon-Pflicht: \(await CallDevices.loopback(asMicrophone: false).map(CallDevices.name) ?? "keins")")
        log("Virtuelles Gerät: \(cable.map(CallDevices.name) ?? "keins")")
        log("Mithören erlaubt: \(await CallMouth.canHear())")
        guard let cable else { return }
        func input() -> String { CallDevices.name(CallDevices.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))) }
        let before = input()
        do { try await CallDevices.routeInput(to: cable) } catch { log(error.localizedDescription) }
        try? await Task.sleep(for: .milliseconds(300))
        let during = input()
        CallDevices.restoreInput()
        try? await Task.sleep(for: .milliseconds(300))
        log("Mikrofon: \(before) → \(during) → \(input())")
    }

    /// Fünf typische Gesprächslagen: Entscheidet das Modell richtig und schnell genug fürs Telefon?
    @MainActor private static func models() async {
        let now = Date(), cal = Calendar.current
        var day = cal.date(byAdding: .day, value: 14, to: cal.startOfDay(for: now))!
        while cal.component(.weekday, from: day) != 3 { day = cal.date(byAdding: .day, value: 1, to: day)! }
        func clock(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: day)! }
        let planner = CallPlanner(busy: [.init(start: clock(9, 30), end: clock(11, 30))])
        let plan = CallPlan(who: "Zahnarztpraxis Test", number: "", request: "einen Termin zur Zahnreinigung vereinbaren", wishes: "in den nächsten Wochen, werktags",
                            details: "gesetzlich versichert, war schon Patient", minutes: 60, title: "Zahnreinigung", caller: "Max Mustermann")
        typealias L = CallSession.Line
        let hello = [L(who: .other, text: "Zahnarztpraxis Test, mein Name ist Schneider, guten Tag."), L(who: .oskar, text: plan.opening)]
        let offer = hello + [L(who: .other, text: "Ja, gerne. Da hätte ich etwas am \(CallPlanner.spoken(clock(10, 0))) frei. Passt das?")]
        let second = offer + [L(who: .oskar, text: "Da geht es leider nicht. Hätten Sie an dem Tag auch nachmittags etwas frei?"),
                              L(who: .other, text: "Dann schaue ich noch mal. Am selben Tag um 15:30 Uhr ginge es auch.")]
        let read = second + [L(who: .oskar, text: "Das passt gut. Ich wiederhole kurz: \(CallPlanner.spoken(clock(15, 30))). Ist das so richtig?"),
                             L(who: .other, text: "Ja, genau, das ist richtig. Bringen Sie bitte die Versichertenkarte mit.")]
        let cases: [(String, [L], (CallMove) -> Bool)] = [
            ("belegt", offer, { $0.action == .sprechen && !$0.say.isEmpty }),
            ("frei", second, { $0.action == .zusagen && CallPlanner.parse($0.start) == clock(15, 30) }),
            ("bestätigt", read, { $0.action == .bestaetigt }),
            ("Rückfrage", hello + [L(who: .other, text: "Gerne. Sagen Sie mir bitte noch das Geburtsdatum?")], { $0.action == .rueckfrage && !$0.detail.isEmpty }),
            ("warten", hello + [L(who: .other, text: "Einen Moment bitte, ich verbinde Sie.")], { $0.action == .warten }),
        ]
        // Bewusst nur, was OSKAR wirklich benutzt: Ein Lauf über alle Modelle der KI-Toolbox sprengt deren Budget
        let minds = CallBrain(plan: plan).minds
        let lines = await withTaskGroup(of: String.self) { group in
            for mind in minds {
                group.addTask { @MainActor in
                    let brain = CallBrain(plan: plan)
                    var out: [String] = [], ok = 0, times: [Double] = []
                    for (what, talk, good) in cases {
                        let t0 = Date()
                        do {
                            let m = try await brain.ask(mind, system: brain.system(overview: planner.overview(minutes: 60)), prompt: CallBrain.prompt(talk, notes: [], plan: plan), limit: 12)
                            times.append(Date().timeIntervalSince(t0))
                            if good(m) { ok += 1 }
                            out.append("\(what) \(good(m) ? "ok" : "FALSCH (\(m.action.rawValue)|\(m.say.prefix(70))|\(m.start)|\(m.detail.prefix(40)))")")
                        } catch { out.append("\(what): \(error.localizedDescription.prefix(60))"); if out.count == 2, times.isEmpty { break } }
                    }
                    return "\(ok)/5  " + times.map { String(format: "%.1f", $0) }.joined(separator: " ") + " s  \(mind.name): " + out.joined(separator: " · ")
                }
            }
            return await group.reduce(into: [String]()) { $0.append($1) }
        }
        lines.sorted(by: >).forEach { log($0) }
    }

    @MainActor private static func talk(_ mode: String) async {
        // Belegt: morgen in einer Woche vormittags. Die Praxis bietet erst genau das an, dann den freien Nachmittag.
        let cal = Calendar.current
        var day = cal.date(byAdding: .day, value: 14, to: cal.startOfDay(for: Date()))!
        while cal.component(.weekday, from: day) != 3 { day = cal.date(byAdding: .day, value: 1, to: day)! }
        let busy = cal.date(bySettingHour: 10, minute: 0, second: 0, of: day)!, free = cal.date(bySettingHour: 15, minute: 30, second: 0, of: day)!
        let planner = CallPlanner(busy: [.init(start: busy.addingTimeInterval(-1800), end: busy.addingTimeInterval(5400))])
        let wire = PracticeWire(busy: CallPlanner.spoken(busy), free: CallPlanner.spoken(free))
        let s = CallSession.shared
        s.dryRun = true
        CallBrain.trace = { log("         \($0)") }
        var said: String?
        s.onFinished = { said = $0 }
        s.begin(CallPlan(who: "Zahnarztpraxis Test", number: "+490000000", request: "einen Termin zur Zahnreinigung vereinbaren", wishes: "in den nächsten Wochen, werktags",
                         details: "gesetzlich versichert, war schon Patient", minutes: 60, title: "Zahnreinigung", caller: "Max Mustermann"), wire: wire, planner: planner)
        let t0 = Date()
        var shown = 0
        while said == nil, Date().timeIntervalSince(t0) < 170 {
            try? await Task.sleep(for: .milliseconds(100))
            if case .asking = s.phase { s.tell("Der erste Januar 1990") }
            while shown < s.lines.count, s.phase != .speaking || shown < s.lines.count - 1 {
                let l = s.lines[shown]; shown += 1
                log(String(format: "%5.1f s  %@: %@", Date().timeIntervalSince(t0), l.who == .oskar ? "OSKAR " : l.who == .other ? "Praxis" : "Notiz ", l.text))
            }
        }
        log("Ergebnis: \(said ?? "keins (Zeit abgelaufen)")")
        log(String(format: "Pause bis zu OSKARs Antwort: %@ s", wire.delays.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
        log(s.booked == free ? "BESTANDEN: der freie Termin, nicht der belegte" : "FEHLER: vereinbart \(s.booked.map(CallPlanner.spoken) ?? "nichts"), erwartet \(CallPlanner.spoken(free))")
    }
}

/// Gespielte Praxis: antwortet nach Drehbuch, sobald OSKAR ausgeredet hat. Ihr Ton geht direkt in OSKARs Ohr (ohne Process Tap),
/// OSKARs Stimme wird wirklich gesprochen, aber von niemandem abgehört.
@MainActor
private final class PracticeWire: CallWire {
    private let script: [String]
    private var step = 0
    private var up = false
    private var sink: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var player: Task<Void, Never>?
    private let writer = AVSpeechSynthesizer()
    private(set) var delays: [Double] = []

    init(busy: String, free: String) {
        script = ["Zahnarztpraxis Test, mein Name ist Schneider, guten Tag.",
                  "Ja, gerne. Da hätte ich etwas am \(busy) frei. Passt das?",
                  "Dann schaue ich noch mal. Am \(free) ginge es auch.",
                  "Ja, genau, das ist richtig. Bringen Sie bitte die Versichertenkarte mit.",
                  "Gerne. Auf Wiederhören."]
    }

    var isUp: Bool { up }
    func open(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws { sink = onBuffer }
    func hangUp() { up = false; player?.cancel() }
    func close() { sink = nil }

    func dial(_ number: String, while wanted: () -> Bool) async -> Bool {
        up = true
        player = Task { await perform() }
        return true
    }

    private func perform() async {
        let s = CallSession.shared
        while up, step < script.count, !Task.isCancelled {
            await say(script[step]); step += 1
            CallSelfTest.log("         Praxis hat ausgeredet")
            let ended = Date()
            var spoke = false
            // Warten, bis OSKAR geantwortet hat und wieder zuhört
            while up, !Task.isCancelled {
                await silence(0.1)
                if s.phase == .speaking, !spoke { spoke = true; delays.append(Date().timeIntervalSince(ended)) }
                if spoke, s.phase == .listening { break }
            }
            await silence(0.6)
        }
        while up, !Task.isCancelled { await silence(0.1) }
    }

    private func say(_ t: String) async {
        let u = AVSpeechUtterance(string: t)
        u.voice = SpeechOutput.bestVoice(for: "de-DE")
        let parts = BufferCollector()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            writer.write(u) { b in
                guard let p = b as? AVAudioPCMBuffer else { return }
                if p.frameLength == 0 { if once.claim() { c.resume() } } else { parts.add(p) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { if once.claim() { c.resume() } }
        }
        guard let all = parts.joined(to: SpeechOutput.playFormat), let sink else { return }
        await Self.stream(all, to: sink)
    }

    /// Abseits des Haupt-Threads, wie der echte Ton: Stockt die Oberfläche, darf die Praxis nicht mitten im Wort verstummen.
    private nonisolated static func stream(_ all: AVAudioPCMBuffer, to sink: @Sendable (AVAudioPCMBuffer) -> Void) async {
        guard let src = all.floatChannelData?[0] else { return }
        // In Echtzeit, in kleinen Stücken – wie aus der Leitung
        let chunk = 1200, n = Int(all.frameLength), t0 = Date()
        for i in stride(from: 0, to: n, by: chunk) {
            guard let b = AVAudioPCMBuffer(pcmFormat: all.format, frameCapacity: AVAudioFrameCount(chunk)) else { return }
            let len = min(chunk, n - i)
            b.frameLength = AVAudioFrameCount(len)
            b.floatChannelData![0].update(from: src + i, count: len)
            sink(b)
            let due = Double(i + len) / 24_000 - Date().timeIntervalSince(t0)
            if due > 0 { try? await Task.sleep(for: .seconds(due)) }
        }
    }

    private func silence(_ seconds: Double) async {
        if let b = AVAudioPCMBuffer(pcmFormat: SpeechOutput.playFormat, frameCapacity: AVAudioFrameCount(seconds * 24_000)) {
            b.frameLength = b.frameCapacity
            memset(b.floatChannelData![0], 0, Int(b.frameLength) * 4)
            sink?(b)
        }
        try? await Task.sleep(for: .seconds(seconds))
    }
}
#endif
