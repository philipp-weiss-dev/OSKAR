import Foundation
import AVFoundation
import SilentSpeechKit
import CoreML
import Observation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ChatLine: Identifiable, Equatable {
    enum Role { case user, oskar, system, tool }
    let id: UUID
    let role: Role
    let text: String
    /// Nur bei role == .tool: der Arbeitsschritt.
    var step: ToolStep?
    /// Mitgeschickte Fotos (z. B. Unbekannte am Mac, während man weg war).
    var photos: [URL] = []
    /// Bleibt auf diesem Gerät: lokal ermittelt (Rewind, letzte Fenster, Mails, Besuche). Geht weder auf ein anderes Gerät
    /// (`Handoff.visible`) noch in den Verlauf eines Modells.
    var localOnly = false

    init(role: Role, text: String, id: UUID = UUID(), step: ToolStep? = nil, photos: [URL] = [], localOnly: Bool = false) {
        self.id = id; self.role = role; self.text = text; self.step = step; self.photos = photos; self.localOnly = localOnly
    }
}

/// Ein Werkzeugaufruf, wie er im Verlauf erscheint.
struct ToolStep: Equatable {
    enum State: Equatable { case running, done, failed, denied, needsInfo }
    let name: String
    let input: JSON
    var state: State = .running
    var result = ""
    let started = Date()
    var duration: TimeInterval = 0
}

/// Zentrale App-Logik: verbindet Agent, Stimme, Schwarm und SafeWake.
@MainActor
@Observable
final class AppModel {
    var lines: [ChatLine] = []
    /// Letzte echte Aufgabe (für „nochmal“).
    @ObservationIgnored private var lastTask: String?
    /// Letzter Direktbefehl (ohne Modell ausgeführt) – „nochmal“ wiederholt ihn.
    @ObservationIgnored private var lastDirect: (text: String, at: Date)?
    var status = ""
    var partial = ""
    var isBusy = false
    /// Gesprächsmodus: freihändig hin und her, ohne Antippen.
    var voiceMode = false
    /// Laufende Übungs-Simulation (Rollenspiel), sonst nil.
    var simulation: RolePlay?
    @ObservationIgnored private var replyFinished = true
    #if DEBUG
    static var demoTestStarted = false
    #endif
    /// Letzte Eingabe wurde von OSKAR an einer Satzgrenze beendet (langer Monolog).
    @ObservationIgnored private var tookOver = false
    var lastBriefing: Briefing?
    /// Welches Modell zuletzt geantwortet hat ("lokal", "KIT KI-Toolbox", "Claude").
    var backendLabel = ""
    /// Name der gerade sprechenden Persona (Titel oben).
    var personaName = "OSKAR"
    /// Wolkenfarbe der sprechenden Persona – auch Akzentfarbe der Schrift.
    var personaColor = Persona.RGB.oskar
    /// Lautlos sprechen (Lippenlesen über die Frontkamera)
    @ObservationIgnored let silent = SilentSpeech()

    private let agent = Assistant()
    private var voiceTask: Task<Void, Never>?

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["OSKAR_SPEECH_TEST"] != nil { SpeechOutput.selfTest() }
        #if os(macOS)
        if ProcessInfo.processInfo.environment["OSKAR_COPILOT_TEST"] != nil { CopilotSelfTest.run() }
        if ProcessInfo.processInfo.environment["OSKAR_CALL_TEST"] != nil { CallSelfTest.run() }
        if ProcessInfo.processInfo.environment["OSKAR_FILES_TEST"] != nil { FilesSelfTest.run(self) }
        if ProcessInfo.processInfo.environment["OSKAR_TASTE_TEST"] != nil { TasteSelfTest.run(self) }
        if ProcessInfo.processInfo.environment["OSKAR_CREATION_TEST"] != nil { CreationSelfTest.run(self) }
        if ProcessInfo.processInfo.environment["OSKAR_BOARD_TEST"] != nil { BoardSelfTest.run(self) }
        if let ref = ProcessInfo.processInfo.environment["OSKAR_VOICE_TEST"] { CloneVoiceServer.selfTest(ref: ref) }
        if ProcessInfo.processInfo.environment["OSKAR_PRON_TEST"] != nil {
            Task { @MainActor in
                for t in ["Die EU und die G20 treffen sich in Miami.", "Der Weg ist das Ziel, aber jetzt bin ich weg.",
                          "Die SPD, CDU und das BSW streiten; die NATO schweigt.", "Am 15.12.2026 um 7:30 Uhr hat es 3,5 Grad.",
                          "Über 1.000 LKWs standen im Stau, das war 1989 schon so.", "Die AfD und die GmbH zahlen 20 % mehr.",
                          "Das ist SEHR wichtig, sagt der TÜV.",
                          "1. Milch\n2. Eier", "Im 5. Stock, am 5. Januar, der 2. Versuch.", "Das macht 5. Danach gehen wir.", "Sure, the EU summit starts at 10 and costs 2.5 million."] {
                    let lang = SpeechOutput.detectLanguage(t)
                    print("[OSKAR.Pron] \(t)\n           → \(Pronunciation.forClone(lang.hasPrefix("de") ? Anglicisms.apply(t) : t, language: lang))")
                }
                print("[OSKAR.Pron] fertig")
            }
        }
        #endif
        #if os(iOS)
        // Tafel im Simulator ansehen: OSKAR_BOARD_SCENES = Zeilen, mit | getrennt
        if let scene = ProcessInfo.processInfo.environment["OSKAR_BOARD_SCENES"] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                SwarmBoard.shared.write(BoardScript.parse(scene.replacingOccurrences(of: "|", with: "\n")))
            }
        }
        #endif
        if ProcessInfo.processInfo.environment["OSKAR_SMARTTURN_TEST"] != nil {
            SmartTurn.shared.load()
            Task { @MainActor in
                for _ in 0..<60 where !SmartTurn.shared.available && SmartTurn.shared.status == "Nicht geladen." {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                try? await Task.sleep(for: .seconds(1))
                print("[OSKAR.SmartTurn] \(SmartTurn.shared.status)")
            }
        }
        #endif
        agent.onStatus = { [weak self] s in self?.status = s }
        CopilotSession.shared.speak = { [weak self] text, urgent in await self?.copilotSay(text, urgent: urgent) }
        ToolBox.onEvent = { [weak self] event in self?.record(event) }
        SafeWakeRunner.onBriefing = { [weak self] b, result in
            guard let self else { return }
            self.lastBriefing = b
            if !self.lines.contains(where: { $0.text == b.briefing }) {
                self.lines.append(.init(role: .oskar, text: b.briefing))
            }
            if !result.isEmpty {
                let ok = result.hasPrefix("Spiele „")
                Task { await ToolBox.report("play_music", ["query": .string(b.song_query)]) {
                    ok ? .text(result) : .error(result)
                } }
            }
            #if os(macOS)
            // Ohne Musik – oder wenn ein Klingeln das Briefing unterbrochen hat und der Song erst noch kommt
            if result.isEmpty { return }
            #endif
            self.lines.append(.init(role: .system, text: "\(result) – \(b.song_reason)"))
        }
        NotificationCenter.default.addObserver(forName: .startSafeWake, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.runSafeWake() }
        }
    }

    /// True, wenn gerade kein einziges Modell nutzbar ist.
    var needsSetup: Bool { (try? Assistant.plan()) == nil }

    /// Nach dem Start prüfen, ob die App von einem Wecker/Kurzbefehl geöffnet wurde.
    /// `onLaunch` hängt an `.onAppear` des Fensters – das feuert öfter (Fenster wieder geöffnet, Wiederherstellung).
    /// Hintergrunddienste (Rewind, Anwesenheit, Situationen …) dürfen aber nur einmal starten.
    @ObservationIgnored private var launched = false

    func onLaunch() {
        #if DEBUG
        fputs(launched ? "ONLAUNCH erneut – übersprungen\n" : "ONLAUNCH\n", stderr)
        #endif
        guard !launched else { return }
        launched = true
        // Grundstimmung klingt über die Zeit ab – Ruhe-Schwarm ab und zu nachziehen
        MoodState.refreshSwarm()
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(120))
                MoodState.refreshSwarm()
            }
        }
        // Persona-Wechsel: Wolke umfärben, Titel und Stimme nachziehen
        var shownPersona = Personas.active.id
        Personas.onChange = { p in
            // Andere Persona: Der Schwarm wirbelt beim Umfärben. Nur an derselben etwas geändert: bloß umfärben
            let other = p.id != shownPersona
            shownPersona = p.id
            Task { @MainActor [weak self] in
                if other { SwarmSignal.shared.turn(to: p.color) } else { SwarmSignal.shared.color = p.color }
                self?.personaName = p.name
                self?.personaColor = p.color
                Fillers.prepare()
                #if os(macOS)
                CloneVoiceServer.shared.prepareIfSelected()
                if Prefs.language.hasPrefix("de") { CloneVoiceServer.shared.prefillPhrases(AppModel.allConfirmations) }
                #endif
            }
        }
        // Start-Persona (falls nicht OSKAR): Wolke, Titel und Stimme gleich passend
        if !Personas.active.isDefault { Personas.onChange?(Personas.active) }
        AppIconSync.refresh()
        agent.prewarm()
        #if os(macOS)
        if CloneVoiceServer.neededByAnyPersona { CloneVoiceServer.shared.start() }
        // Nach einem Absturz mitten im Anruf stünde das Mikrofon sonst noch auf dem virtuellen Gerät
        CallDevices.restoreInput()
        CallSession.shared.onBegin = { [weak self] in
            AudioRewind.shared.stop() // Telefonate landen auch nicht im 60-Sekunden-Puffer
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CallSession.shared.quit() }
        }
        CallSession.shared.onFinished = { [weak self] said in
            AudioRewind.shared.start()
            self?.announce(said, .due)
        }
        #endif
        #if DEBUG
        // Diagnose: App mit Startargument „-oskarTestSpotify <Song>“ starten → spielt den Song und protokolliert.
        if let q = UserDefaults.standard.string(forKey: "oskarTestSpotify") {
            Task { try? await Task.sleep(for: .seconds(2)); SpotifyService.log("Ergebnis: \(await SpotifyService.play(query: q))") }
        }
        #if os(iOS) && canImport(AlarmKit)
        // Diagnose: „-oskarTestSafeWake 1“ → Aufstehkontrolle ohne Nachwecker, nur Protokoll
        if UserDefaults.standard.string(forKey: "oskarTestSafeWake") != nil, #available(iOS 26.0, *) {
            Task {
                try? await Task.sleep(for: .seconds(2))
                WakeCheck.requestMotionPermission()
                WakeCheck.shared.begin(dryRun: true)
                WakeCheck.shared.keepAliveUntilDeadline()
            }
        }
        #endif
        #if os(iOS) && canImport(AlarmKit)
        if UserDefaults.standard.string(forKey: "oskarTestNotify") != nil, #available(iOS 26.0, *) {
            Task { try? await Task.sleep(for: .seconds(2)); WakeCheck.postAwake(round: 0, walked: true) }
        }
        #endif
        #if os(macOS)
        // Diagnose: „-oskarTestInspect <App>“ → Fensterliste der App ins Protokoll (nur lesen)
        if let app = UserDefaults.standard.string(forKey: "oskarTestInspect") {
            Task { try? await Task.sleep(for: .seconds(2)); SpotifyService.log("Inspect:\n" + MacUI.dumpTree(app: app) + "\n---\n" + ((try? MacUI.inspect(app: app)) ?? "Fehler")) }
        }
        #endif
        // Diagnose: „-oskarTestWake a.aiff,b.aiff“ → „Hey Oskar“ an Dateien prüfen
        if let files = UserDefaults.standard.string(forKey: "oskarTestWake") { Task { await WakeWord.selfTest(files) } }
        #if DEBUG
        // Diagnose: „-oskarTestVoices bekannt.wav,gemisch.wav“ → Stimmfilter an Dateien prüfen
        if let files = UserDefaults.standard.string(forKey: "oskarTestVoices") { Task { await VoiceGate.selfTest(files) } }
        #endif
        // Diagnose: „-oskarTestListen 1“ → einmal zuhören (Pegel im Protokoll)
        if UserDefaults.standard.string(forKey: "oskarTestListen") != nil {
            Task { try? await Task.sleep(for: .seconds(2)); listenOnce() }
        }
        // Lautlos sprechen eingeschaltet → Lippenlese-Netz im Hintergrund laden, damit das erste Antippen schnell ist
        if Prefs.silentSpeech && englishLipModelBundled {
            Task { try? await Task.sleep(for: .seconds(3)); await prepareFreeReading() }
        }
        // Diagnose: „-oskarTestAVSR 1“ → englisches Lippenlese-Modell laden und Documents/sample.gray (88×88, 25 fps) lesen
        if UserDefaults.standard.string(forKey: "oskarTestAVSR") != nil {
            Task {
                var t = Date()
                let reader = await Task.detached { EnglishLipReader(bundle: .main) }.value
                SpotifyService.log("AVSR: geladen=\(reader != nil) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sample.gray")
                guard let reader else { SpotifyService.log("AVSR: kein Modell"); return }
                SpotifyService.log("AVSR: Strahlbreite \(reader.beam)")
                // Ohne Probe: glattes Kunstvideo (nur für die Rechenzeit)
                var synthetic = [UInt8](repeating: 0, count: 150 * 7744)
                for i in synthetic.indices {
                    let phase: Double = Double(i % 7744) / 300 + Double(i / 7744) / 4
                    synthetic[i] = UInt8(128 + 40 * sin(phase))
                }
                let gray = (try? Data(contentsOf: url)) ?? Data(synthetic)
                let total = gray.count / 7744
                for n in [total, total, 80, 63, 81] { // gleiche Länge = warm, andere Längen: neu übersetzen?
                    t = Date()
                    let text = (try? await reader.read(MouthClip(gray: gray.prefix(n * 7744), count: n, fps: 25))) ?? "Fehler"
                    SpotifyService.log("AVSR: \(n) Bilder „\(text)“ in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
                }
            }
        }
        #if DEBUG && os(macOS)
        // Diagnose: „-oskarTestPersonalLoad <ordner>“ → Export aus personalize.py kompilieren, laden, eine Probe lesen
        if let dir = UserDefaults.standard.string(forKey: "oskarTestPersonalLoad") {
            Task.detached {
                let src = URL(fileURLWithPath: dir), out = src.appendingPathComponent("compiled")
                try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                do {
                    for name in ["AVSREncoder", "AVSRDecoder"] {
                        let c = try await MLModel.compileModel(at: src.appendingPathComponent("\(name).mlpackage"))
                        try? FileManager.default.removeItem(at: out.appendingPathComponent("\(name).mlmodelc"))
                        try FileManager.default.moveItem(at: c, to: out.appendingPathComponent("\(name).mlmodelc"))
                    }
                    try? FileManager.default.copyItem(at: src.appendingPathComponent("avsr_vocab.txt"), to: out.appendingPathComponent("avsr_vocab.txt"))
                    guard let r = EnglishLipReader(directory: out) else { fputs("[OSKAR] " + "PERSONAL: laden fehlgeschlagen" + "\n", stderr); return }
                    for f in (UserDefaults.standard.string(forKey: "oskarTestPersonalClips") ?? "").split(separator: ",") {
                        let g = try Data(contentsOf: URL(fileURLWithPath: String(f)))
                        let text = try await r.read(MouthClip(gray: g, count: g.count / 7744, fps: 25))
                        fputs("[OSKAR] " + "PERSONAL: \((String(f) as NSString).lastPathComponent) → „\(text)“" + "\n", stderr)
                    }
                    fputs("[OSKAR] " + "PERSONAL fertig, Strahl \(r.beam)" + "\n", stderr)
                } catch { fputs("[OSKAR] " + "PERSONAL Fehler: \(error)" + "\n", stderr) }
            }
        }
        #endif
        // Diagnose: „-oskarTestEmbed 1“ → Rechenzeit der Netz-Merkmale für typische Satzlängen (ohne Kamera)
        if UserDefaults.standard.string(forKey: "oskarTestEmbed") != nil {
            Task {
                var t = Date()
                let reader = await Task.detached { EnglishLipReader(bundle: .main) }.value
                SpotifyService.log("Embed: geladen=\(reader != nil) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
                guard let reader else { return }
                for n in [45, 60, 90, 60, 45, 120, 75, 60] { // Bilder bei 30 fps
                    var g = Data(count: n * MouthClip.size * MouthClip.size)
                    for i in g.indices { g[i] = UInt8((i * 7 + i / 7744 * 13) % 256) }
                    t = Date()
                    let v = try? await reader.embed(MouthClip(gray: g, count: n, fps: 30))
                    SpotifyService.log("Embed: \(n) Bilder → \(v?.count ?? 0) Vektoren in \(String(format: "%.2f", Date().timeIntervalSince(t))) s")
                }
                SpotifyService.log("Embed fertig")
            }
        }
        // Diagnose: „-oskarTestProfile 1“ → Export, Änderung, Import mit falschem/richtigem Passwort
        if UserDefaults.standard.string(forKey: "oskarTestProfile") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let before = (Prefs.userName, Prefs.personality.summary, Prefs.facts.count, AlarmStore.shared.alarms.count, Keychain.get("kitToolboxKey"))
                Keychain.set("kitToolboxKey", "test-geheim-123")
                do {
                    let data = try ProfileTransfer.export(password: "richtig123", options: .init())
                    SpotifyService.log("Profil: \(data.count) Bytes, enthält Klartext-Schlüssel: \(String(data: data, encoding: .utf8)?.contains("test-geheim") == true)")
                    Prefs.userName = "GEÄNDERT"; Keychain.set("kitToolboxKey", "")
                    do { _ = try await ProfileTransfer.importProfile(data, password: "falsch") } catch { SpotifyService.log("Falsches Passwort → \(error.localizedDescription)") }
                    let s = try await ProfileTransfer.importProfile(data, password: "richtig123")
                    SpotifyService.log("Import: \(s.settings) Einstellungen, \(s.secrets) Schlüssel")
                    let after = (Prefs.userName, Prefs.personality.summary, Prefs.facts.count, AlarmStore.shared.alarms.count, Keychain.get("kitToolboxKey"))
                    SpotifyService.log("Vorher: \(before) | Nachher: \(after)")
                } catch { SpotifyService.log("Profil-Fehler: \(error.localizedDescription)") }
                Keychain.set("kitToolboxKey", before.4)
            }
        }
        #if os(iOS)
        // Diagnose: „-oskarTestBgSpeak 1“ → App öffnen, 6 s „Modell-Wartezeit“, dann im Hintergrund sprechen
        if UserDefaults.standard.string(forKey: "oskarTestBgSpeak") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                _ = await AppLauncher.openApp("karten", text: "Schlossplatz Karlsruhe")
                SpotifyService.log("Sprechen startet, App-Zustand: \(UIApplication.shared.applicationState == .background ? "Hintergrund" : "vorne/inaktiv")")
                await SpeechOutput.shared.speak("Ich habe die Karte geöffnet. Bis zum Schlossplatz sind es nur wenige Minuten.")
                BackgroundSpeech.release()
                SpotifyService.log("Sprechen fertig")
            }
        }
        #endif
        // Diagnose: „-oskarTestPlaces Pizzeria“ → Ortssuche ohne Navigation
        if let q = UserDefaults.standard.string(forKey: "oskarTestPlaces") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                SpotifyService.log("Orte: " + (await AppLauncher.findPlaces(q)).replacingOccurrences(of: "\n", with: " | "))
                SpotifyService.log(AppLauncher.showPlaces("1, 2, 3"))
                let t = Date()
                await SpeechOutput.shared.speak("Ich habe dir drei Pizzerien in der Nähe auf der Karte markiert.")
                BackgroundSpeech.release()
                SpotifyService.log("Gesprochen, Start nach \(String(format: "%.1f", Date().timeIntervalSince(t))) s inkl. Sprechen")
            }
        }
        // Diagnose: „-oskarTestBrowser 'search;Wetter Karlsruhe|read|click;3'“
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestBrowser") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                for c in cmds.split(separator: "|") {
                    let p = c.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                    let arg = p.count > 1 ? p[1] : nil
                    let r = await OskarBrowser.shared.run(action: p[0], url: arg, query: arg, target: arg,
                                                          text: p.count > 2 ? p[2] : nil, submit: false)
                    SpotifyService.log("Browser „\(c)“ → \(r.prefix(700).replacingOccurrences(of: "\n", with: " ⏎ "))")
                }
                let size = try? await OskarBrowser.shared.webView.evaluateJavaScript("innerWidth + 'x' + innerHeight")
                SpotifyService.log("Browser-Ansicht: \(size ?? "?") (Bildschirm \(OskarBrowser.screenSize))")
            }
        }
        // Diagnose: „-oskarTestAlarm 'set;06:30;werktags|list|disable;06:30|delete;06:30'“
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestAlarm") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                for c in cmds.split(separator: "|") {
                    let p = c.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
                    func at(_ i: Int) -> String? { i < p.count && !p[i].isEmpty ? p[i] : nil }
                    let r = await AlarmControl.run(action: p[0], time: at(1), repeatRule: at(2), date: at(3), label: at(4), newTime: at(5))
                    SpotifyService.log("Wecker „\(c)“ → \(r)")
                }
            }
        }
        // Diagnose: „-oskarTestRender <Ordner>::<Satz1>|<Satz2>“ → Thorsten-Ausgabe als piper_1.wav … speichern (Stimmvergleich)
        if let spec = UserDefaults.standard.string(forKey: "oskarTestRender"), let sep = spec.range(of: "::") {
            let dir = URL(fileURLWithPath: String(spec[..<sep.lowerBound]))
            let texts = spec[sep.upperBound...].split(separator: "|").map(String.init)
            Task {
                for (i, t) in texts.enumerated() {
                    let t0 = Date()
                    guard let buf = await ThorstenVoice.shared.synthesize(Anglicisms.apply(t), speed: SpeechOutput.thorstenSpeed(nil)) else { continue }
                    let secs = Date().timeIntervalSince(t0)
                    let url = dir.appendingPathComponent("\(ThorstenVoice.shared.engineName.lowercased())_\(i + 1).wav")
                    if let f = try? AVAudioFile(forWriting: url, settings: buf.format.settings) { try? f.write(from: buf) }
                    SpotifyService.log("Render \(i + 1): \(String(format: "%.2f", secs)) s Rechenzeit für \(String(format: "%.2f", Double(buf.frameLength) / buf.format.sampleRate)) s Audio")
                }
                SpotifyService.log("Render fertig")
            }
        }
        if let say = UserDefaults.standard.string(forKey: "oskarTestSpeak") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let t0 = Date()
                SpotifyService.log("Sprechtest startet")
                await SpeechOutput.shared.speak(say)
                SpotifyService.log("Sprechtest fertig nach \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            }
        }
        // Diagnose: „-oskarTestCancel <Frage>“ → Frage stellen, nach 4 s abbrechen, dann prüfen, ob die nächste Frage normal klappt
        if let q = UserDefaults.standard.string(forKey: "oskarTestCancel") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                let t0 = Date()
                Task { try? await Task.sleep(for: .seconds(4)); self.cancelThinking() }
                let r = await send(q, speak: false)
                SpotifyService.log("Abbruch-Test: Ergebnis \(r ?? "nil") nach \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, letzte Zeile: \(lines.last?.text ?? "")")
                let r2 = await send("Antworte nur mit dem Wort Hallo.", speak: false)
                SpotifyService.log("Abbruch-Test: Folgefrage → \(r2 ?? "nil")")
            }
        }
        if let cmds = UserDefaults.standard.string(forKey: "oskarTestSend") {
            Task {
                for c in cmds.split(separator: "|") {
                    let r = await send(String(c), speak: false)
                    SpotifyService.log("Befehl „\(c)“ → \(r?.isEmpty == true ? "still erledigt" : r ?? "Fehler: \(self.lines.last?.text ?? "")")")
                    try? await Task.sleep(for: .seconds(4))
                    SpotifyService.log("Läuft: \(String(describing: await SpotifyService.isAnythingPlaying()))")
                }
            }
        }
        if let actions = UserDefaults.standard.string(forKey: "oskarTestControl") {
            Task {
                for a in actions.split(separator: ",") {
                    SpotifyService.log("Steuerung \(a): \(await SpotifyService.control(String(a), volume: 60))")
                    try? await Task.sleep(for: .seconds(3))
                    SpotifyService.log("Läuft: \(String(describing: await SpotifyService.isAnythingPlaying()))")
                }
            }
        }
        #endif
        if SafeWakeTrigger.consumePending() { runSafeWake() }
        startSituationWatch()
        startWakeWord()
        // Ein Wesen, mehrere Geräte (tut nichts, solange es nicht eingeschaltet ist)
        Handoff.shared.start(self)
        // Nachtschicht: macht Platz, solange hier gesprochen, zugehört oder gedacht wird
        NightShift.shared.isForegroundBusy = { [weak self] in
            guard let self else { return false }
            return self.isBusy || self.isListening || self.voiceMode || self.simulation != nil || SpeechOutput.shared.isSpeaking || Self.cameraOpen
        }
        NightShift.shared.start()
        #if os(macOS)
        MusicDucker.shared.recover()
        MacAlarms.shared.start(
            isListening: { [weak self] in self?.isListening == true },
            report: { [weak self] text in self?.announce(text, .report, speak: false) },
            startBriefing: { [weak self] in self?.briefAfterAlarm() })
        PhoneAlarms.shared.report = { [weak self] text in self?.announce(text, .report, speak: false) }
        RewindRecorder.shared.start()
        AudioRewind.shared.start()
        ThreadResume.shared.start()
        PointContext.shared.start()
        ControlPanel.shared.start(self)
        #endif
    }

    /// „Hey Oskar“ bzw. „Hey Jarvis“ (Einstellungen): im Leerlauf auf die Anrede warten, dann zuhören wie nach dem Antippen.
    private func startWakeWord() {
        KnownVoices.shared.prepare()
        WakeWord.shared.start(
            isAllowed: { [weak self] in
                guard let self, !self.voiceMode, self.isFree || (self.alarmRinging && !self.isListening && !self.isBusy) else { return false }
                #if os(macOS)
                if CallSession.shared.isActive { return false } // Mikrofon gehört gerade dem Anruf
                #endif
                return true
            },
            onWake: { [weak self] persona in
                // „Hey Jarvis“: Wer gerufen wird, übernimmt – außer es klingelt, dann geht es um den Wecker
                if let self, !self.alarmRinging { self.switchPersona(to: persona) }
                Handoff.shared.userIsHere()
                SwarmSignal.shared.gesture(.perk)
                self?.listenOnce(afterWakeWord: true)
            })
    }

    /// Situations-Erinnerungen: beim Eintreten in den Chat schreiben und – wenn OSKAR gerade frei ist – sagen.
    private func startSituationWatch() {
        // Stille Gesellschaft: kurzer Schlusssatz nach Ablauf der Zeit
        QuietCompany.shared.onEnd = { [weak self] text in self?.announce(text, .casual) }
        let watch = SituationWatch.shared
        watch.onFire = { [weak self] r in
            guard let self else { return }
            SwarmSignal.shared.feel(.neugierig, hold: 4)
            self.announce("Erinnerung: \(r.text)", .due, spoken: "Kleine Erinnerung: \(r.text)")
        }
        watch.start()
        #if os(macOS)
        let presence = PresenceWatch.shared
        presence.onTrustedReturn = {
            SituationWatch.shared.markReturned()
            Handoff.shared.cameBack()
        }
        presence.onWelcomePhotos = { [weak self] text, speak, photos in
            guard let self else { return }
            SwarmSignal.shared.feel(.zuneigung, hold: 4)
            // In stiller Gesellschaft nur hörbar, wenn Unbekannte am Mac waren – die bloße Begrüßung steht dann nur im Chat
            self.announce(text, photos.isEmpty ? .casual : .critical, photos: photos, speak: speak, localOnly: true)
            self.deliverNightReport()
        }
        // Abwesenheit steht fest → freihändiges Zuhören beenden (sonst redet jemand anderes einfach weiter)
        presence.onAway = { [weak self] in
            // Zuerst: Stand des Gesprächs festhalten, bevor es hier endet (eigene Einstellung, sonst nichts)
            Handoff.shared.leftByPresence()
            guard let self, self.voiceMode else { return }
            SpotifyService.log("Anwesenheit: weg – Gesprächsmodus beendet")
            self.stopConversation()
        }
        presence.start()
        #if DEBUG
        if UserDefaults.standard.string(forKey: "oskarTestFaceModel") != nil { _ = FaceGate.shared } // loggt das Verfahren
        if let q = UserDefaults.standard.string(forKey: "oskarTestRewind") {
            Task {
                try? await Task.sleep(for: .seconds(14))
                for input: JSON in [["action": "search", "query": .string(q)], ["action": "summary"], ["action": "at", "time": .string(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]))]] {
                    let out = await RewindTool.run(input)
                    SpotifyService.log("Rewind-Test \(input["action"]?.string ?? ""): \(out.content.string?.prefix(300) ?? "-")")
                }
            }
        }
        if UserDefaults.standard.bool(forKey: "oskarRunShow") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                self.runSafeWake()
            }
        }
        #if os(macOS)
        if UserDefaults.standard.bool(forKey: "oskarTestDemoParse") {
            Task { @MainActor in
                for t in ["Ich zeig dir, wie man die Zeiterfassung macht", "Ich zeige dir mal wie ich meine Spesen einreiche.", "Schau mir zu", "Oskar, schau mal zu wie man den Drucker einrichtet",
                          "Lern von mir", "Zeig mir, wie das Wetter wird", "Ich zeige dir mein Foto", "Let me show you how to export the report"] {
                    print("DSTART \(AppModel.demoStart(t).map { "„\($0)“" } ?? "nil") | \(t)")
                }
                let saved = Routines.all
                Routines.all = [Routine(name: "Zeiterfassung", triggers: ["Zeiterfassung", "Stunden buchen", "Trag meine Zeiten ein"], steps: [DemoStep(kind: .key)])]
                for t in ["Zeiterfassung", "Mach die Zeiterfassung für Projekt Beta", "Buch meine Stunden", "Stunden buchen für heute", "Was ist eine Zeiterfassung?",
                          "Trag meine Zeiten ein", "Wie viele Stunden hat ein Tag", "Lösch den Ablauf Zeiterfassung"] {
                    print("DMATCH \(Routines.match(t)?.name ?? "-") | \(t)")
                }
                Routines.all = saved
                var steps: [DemoStep] = []
                var a = DemoStep(kind: .app); a.app = "Safari"; a.bundle = "com.apple.Safari"; steps.append(a)
                var c = DemoStep(kind: .click); c.app = "Safari"; c.label = "Adresse und Suche"; c.role = "AXTextField"; steps.append(c)
                var ty = DemoStep(kind: .type); ty.text = "zeiterfassung.firma.de"; steps.append(ty)
                var k = DemoStep(kind: .key); k.text = "return"; steps.append(k)
                var c2 = DemoStep(kind: .click); c2.app = "Safari"; c2.label = "Projekt"; c2.role = "AXTextField"; steps.append(c2)
                var ty2 = DemoStep(kind: .type); ty2.text = "Projekt Alpha"; steps.append(ty2)
                var c3 = DemoStep(kind: .click); c3.app = "Safari"; c3.label = "Stunden"; c3.role = "AXTextField"; steps.append(c3)
                var ty3 = DemoStep(kind: .type); ty3.text = "7,5"; steps.append(ty3)
                var c4 = DemoStep(kind: .click); c4.app = "Safari"; c4.label = "Speichern"; c4.role = "AXButton"; steps.append(c4)
                var d = DemoStep(kind: .click); d.app = "Dock"; d.label = "OSKAR"; steps.append(d)
                let cleaned = Demonstrator.cleaned(steps)
                print("DCLEAN \(steps.count) → \(cleaned.count)")
                let r = await DemoLearner.generalize(cleaned, name: "Zeiterfassung")
                print("DLEARN name=\(r.name) | summary=\(r.summary) | triggers=\(r.triggers) | params=\(r.params.map { "\($0.step):\($0.name)=\($0.example)" })")
                let v = await DemoLearner.values(for: r, request: "Mach die Zeiterfassung für Projekt Beta mit 6 Stunden")
                print("DVALUES \(v.sorted { $0.key < $1.key })")
                exit(0)
            }
        }
        // Echter Durchlauf mit TextEdit: vorführen (synthetische Eingaben), lernen, mit anderem Wert nachmachen, aufräumen
        // Aufräumen nach Tests: offene Sichern-Dialoge in TextEdit abbrechen, Testdokumente ohne Sichern schließen
        if UserDefaults.standard.bool(forKey: "oskarTestCleanTE"), !Self.demoTestStarted {
            Self.demoTestStarted = true
            Task { @MainActor in
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first {
                    let ax = AXUIElementCreateApplication(app.processIdentifier)
                    var q = [ax], pressed = 0, seen = 0
                    while !q.isEmpty, seen < 3000 {
                        let e = q.removeFirst(); seen += 1
                        if AX.string(e, kAXRoleAttribute) == "AXButton", ["Abbrechen", "Cancel"].contains(AX.string(e, kAXTitleAttribute) ?? "") {
                            AXUIElementPerformAction(e, "AXPress" as CFString); pressed += 1
                        }
                        q += AX.children(e)
                    }
                    print("CLEAN pressed=\(pressed)")
                    // Sichern-Dialog läuft in einem eigenen Prozess – Escape an TextEdit bricht ihn ab
                    for w in (AX.children(ax)) where AX.string(w, kAXRoleAttribute) == "AXWindow" {
                        app.activate(); try? await Task.sleep(for: .milliseconds(400))
                        AXUIElementPerformAction(w, kAXRaiseAction as CFString); try? await Task.sleep(for: .milliseconds(300))
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { try? MacControl.key("escape") }
                        try? await Task.sleep(for: .milliseconds(400))
                    }
                    try? await Task.sleep(for: .seconds(1))
                    print("CLEAN " + ((try? await MacScript.appleScript("tell application id \"com.apple.TextEdit\" to close every document saving no\ntell application id \"com.apple.TextEdit\" to quit")) ?? "fehler"))
                }
                exit(0)
            }
        }
        if UserDefaults.standard.bool(forKey: "oskarTestDemoLive"), !Self.demoTestStarted {
            Self.demoTestStarted = true
            Task { @MainActor in
                let te = "com.apple.TextEdit"
                let already = NSRunningApplication.runningApplications(withBundleIdentifier: te).filter { !$0.isTerminated && kill($0.processIdentifier, 0) == 0 }
                // Läuft TextEdit ohne offene Dokumente, stört der Test nichts
                let docs = already.isEmpty ? "0" : ((try? await MacScript.appleScript("tell application id \"com.apple.TextEdit\" to count documents")) ?? "?")
                guard already.isEmpty || docs.trimmingCharacters(in: .whitespacesAndNewlines) == "0" else { print("DLIVE skip: TextEdit läuft schon \(already.map { "\($0.processIdentifier) \($0.bundleURL?.path ?? "")" })"); exit(0) }
                @MainActor func front() -> Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == te }
                @MainActor func docText() -> String {
                    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: te).first,
                          let w = AX.focusedWindow(AXUIElementCreateApplication(app.processIdentifier)) else { return "?" }
                    var q = [w], out = ""
                    while !q.isEmpty, out.isEmpty { let e = q.removeFirst(); if AX.string(e, kAXRoleAttribute) == "AXTextArea" { out = AX.string(e, kAXValueAttribute) ?? "" }; q += AX.children(e) }
                    return out
                }
                do {
                    try Demonstrator.shared.start(name: "Notiz anlegen")
                    try await Task.sleep(for: .seconds(2)) // OSKARs eigenes Fenster erst fertig erscheinen lassen
                    _ = try await MacApps.open("TextEdit")
                    for _ in 0..<20 where !front() {
                        NSRunningApplication.runningApplications(withBundleIdentifier: te).first?.activate()
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    try await Task.sleep(for: .seconds(1))
                    guard front() else { print("DLIVE abort: TextEdit nicht vorne"); Demonstrator.shared.cancel(); exit(1) }
                    try MacControl.key("cmd+n"); try await Task.sleep(for: .seconds(1))
                    guard front() else { print("DLIVE abort"); Demonstrator.shared.cancel(); exit(1) }
                    try await MacControl.typeSlowly("Einkaufsliste für Anna"); try await Task.sleep(for: .milliseconds(600))
                    print("DLIVE doc1=\(docText())")
                    let steps = Demonstrator.shared.stop()
                    for (i, s) in steps.enumerated() { print("DSTEP \(i + 1). \(s.spoken) [\(s.kind.rawValue) \(s.bundle)]") }
                    let r = await DemoLearner.generalize(steps, name: "Notiz anlegen")
                    print("DLEARN \(r.name) params=\(r.params.map { "\($0.step):\($0.name)=\($0.example)" })")
                    var values: [Int: String] = [:]
                    if let ti = r.steps.firstIndex(where: { $0.kind == .type }) { values[ti] = "Einkaufsliste für Berta" }
                    let out = await RoutinePlayer.run(r, values: values)
                    try await Task.sleep(for: .milliseconds(600))
                    print("DRUN \(out)")
                    print("DLIVE doc2=\(docText())")
                } catch { print("DLIVE error \(error.localizedDescription)") }
                _ = try? await MacScript.appleScript("tell application id \"com.apple.TextEdit\" to close every document saving no\ntell application id \"com.apple.TextEdit\" to quit")
                exit(0)
            }
        }
        #endif
        if UserDefaults.standard.bool(forKey: "oskarTestModes") {
            Task {
                let spoken = "Morgen wird es kalt, etwa drei Grad, und am Nachmittag regnet es in Karlsruhe."
                for p in ["Morgen wird es kalt etwa", "wird es kalt drei Grad und", "Stopp", "warte mal kurz", "Wie wird das Wetter am Wochenende in Berlin", "morgen kalt regnet Karlsruhe Nachmittag"] {
                    print("BARGE \(AppModel.isBargeIn(p, spoken: spoken)) | \(p)")
                }
                for t in ["Ich wollte fragen, ob du mir", "Wie wird das Wetter morgen in", "Ich habe Wirtschaftsinformatik studiert und", "ähm", "Wie wird das Wetter morgen in Berlin?", "Ja", "Ich möchte morgen nach Berlin fahren", "Also ich glaube das ist eine gute Idee.", "Weil ich, ähm"] {
                    print("SHAPE \(SpeechInput.utteranceShape(t)) | \(t)")
                }
                for p in ["mhm ja genau", "ja okay", "nein warte", "aha stimmt das ist so", "das stimmt nicht", "was meinst du damit"] { print("BARGE \(AppModel.isBargeIn(p, spoken: spoken)) | \(p)") }
                print("STRIP \(AppModel.stripEcho("regnet es in Karlsruhe wie ist es morgen in Berlin", spoken: spoken))")
                for t in ["Danke, das war's", "stopp", "Tschüss", "Wie ist das Wetter?", "Danke Oskar", "Was war's nochmal?"] { print("END \(AppModel.endsConversation(t)) | \(t)") }
                for t in ["Lass uns reden", "Gesprächsmodus an", "Lass uns ein Vorstellungsgespräch üben", "Ich will eine Gehaltsverhandlung simulieren", "Simuliere ein Telefonat mit meinem Vermieter", "Lass uns Englisch sprechen üben", "Ich übe heute Gitarre", "Erinnere mich an die Prüfung"] {
                    print("START conv=\(AppModel.startsConversation(t)) sim=\(RolePlay.match(t)?.title ?? "-") | \(t)")
                }
                do {
                    let p = RolePlay.presets[0]
                    let sim = try RolePlay(title: p.title, scenario: p.scenario + "\nWunsch des Nutzers: Werkstudentenstelle Softwareentwicklung", language: p.language)
                    print("SIM1 \(try await sim.open())")
                    print("SIM2 \(try await sim.reply(to: "Hallo, ich bewerbe mich auf die Werkstudentenstelle in der Softwareentwicklung. Ich studiere Wirtschaftsinformatik im fünften Semester."))")
                    print("SIM3 \(try await sim.reply(to: "Meine größte Schwäche ist, dass ich zu perfektionistisch bin."))")
                    print("FEEDBACK \(try await sim.feedback())")
                    let c = RolePlay.presets[3]
                    let rude = try RolePlay(title: c.title, scenario: c.scenario + "\nWunsch des Nutzers: Kollegen kritisieren ihre neue Marketingidee", language: c.language)
                    _ = try await rude.open()
                    print("R1 \(try await rude.reply(to: "Ich denke, das ist echt eine Scheißidee."))")
                    print("R2 \(try await rude.reply(to: "Weil sie dumm sind."))")
                    print("RUDEFEEDBACK \(try await rude.feedback())")
                } catch { print("SIMFEHLER \(error.localizedDescription)") }
                exit(0)
            }
        }
        if UserDefaults.standard.bool(forKey: "oskarTestShow") {
            Task {
                print("NEWS \(await NewsService.headlines().prefix(3).joined(separator: " | "))")
                do {
                    let b = try await BriefingService.generate()
                    print("BRIEF \(b.briefing)\nSONG \(b.song_query) – \(b.song_reason)")
                } catch { print("SHOWFEHLER \(error.localizedDescription)") }
                exit(0)
            }
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "oskarTestAllow") { AllowRules.selfTest(); exit(0) }
        #if os(macOS)
        if let folder = UserDefaults.standard.string(forKey: "oskarTestAllowShots") { Task { await AllowRulesView.shots(to: folder); exit(0) } }
        #endif
        #endif
        if let question = UserDefaults.standard.string(forKey: "oskarTestNews") {
            // „-oskarTestNews 'was sind die news?'“: Informationsfrage einmal echt durch den Agenten schicken (ohne Vorlesen)
            // und jeden Schritt ausgeben – erwartet: wenige Browser-Schritte, kein Fenster lesen, Antwort mit Schlagzeilen.
            Task {
                for (req, screen) in [("was sind die news?", false), ("Wie hat der KSC gespielt?", false), ("Was kostet ein iPhone 17?", false),
                                      ("Lies mir vor, was in Safari offen ist", true), ("Zeig mir die Tagesschau", true), ("Was steht auf meinem Bildschirm?", true)] {
                    print("NEWSTEST screen=\(ToolBox.requestIsAboutScreen(req) == screen ? "ok  " : "FALSCH") \(ToolBox.requestIsAboutScreen(req)) | \(req)")
                }
                ToolBox.currentRequest = "was sind die news?"; ToolBox.callsThisTurn = []
                ToolBox.webContent = "tagesschau.de"
                for (name, input) in [("mac_ui", ["action": "inspect", "app": "Google Chrome"] as JSON), ("open_url", ["url": "https://www.tagesschau.de"]),
                                      ("mac_applescript", ["script": "tell application \"Google Chrome\" to get title of active tab of front window"]),
                                      ("task_result", ["success": true, "evidence": "x"]), ("browser", ["action": "read"])] {
                    print("NEWSTEST umweg=\(ToolBox.detourAfterReading(name, input) != nil ? "blockiert" : "erlaubt  ") | \(name)")
                }
                print("NEWSTEST verify=\(OskarAgent.needsVerification("")) plan=\(OskarAgent.wantsPlanCheck(["browser"])) planAct=\(OskarAgent.wantsPlanCheck(["browser_act"]))")
                // Mails nur ausgelesen: keine Fensterkontrolle, und die Entwürfe überleben ein knappes „Erledigt.“
                let mails = "durchsuche meine mails nach den letzten Mails von imw und beantworte die letzten sechs und löse auf nachfrage hin"
                let readScript: JSON = ["script": "tell application \"Mail\"\nset m to first message of inbox whose sender contains \"imw\"\nreturn content of m\nend tell"]
                let drafts = String(repeating: "Entwurf: Hallo Peter, das Tool schaue ich mir an. ", count: 20)
                ToolBox.currentRequest = mails; ToolBox.callsThisTurn = ["mac_applescript"]
                var checks: [(String, Bool)] = [
                    ("Auslesen ist keine Änderung", ToolBox.onlyReads("mac_applescript", readScript)),
                    ("activate ist eine", !ToolBox.onlyReads("mac_applescript", ["script": "tell application \"Mail\" to activate"])),
                    ("löse auf Nachfrage trennt nichts", !ToolBox.goalIsRemoval),
                    ("löse die Verbindung trennt", ToolBox.isRemoval("löse die Verbindung zu invoiceflow")),
                    ("anschließend/Entfernung trennt nichts", !ToolBox.isRemoval("nenn mir anschließend die Entfernung")),
                    ("schließe trennt", ToolBox.isRemoval("schließe das Fenster")),
                    ("Entwürfe ohne Kontrolle", !OskarAgent.needsVerification(drafts)),
                    ("knappe Behauptung wird geprüft", OskarAgent.needsVerification("Ist gelöscht.")),
                    ("will eine Antwort", ToolBox.wantsAnswer(mails)),
                    ("Tool-Sätze bleiben", OskarAgent.prose(drafts).contains("Tool")),
                ]
                ToolBox.macChanges = 1
                let held = OskarAgent.HeldAnswer(drafts, at: 0)
                ToolBox.taskResult = (true, "x")
                checks.append(("Entwürfe statt Erledigt", held?.replaces("Erledigt.") == true))
                ToolBox.macChanges = 2
                checks.append(("nach weiterer Änderung nicht", held?.replaces("Verbunden.") == false))
                // „Lösche den Ordner …“ darf nie das Gedächtnis treffen
                let vpn = [Fact(text: "Wenn ich möchte dass du mich mit der vpn verbindest meine ich: suche im Download Ordner den Ordner admin da findest du die Zugangsdaten", topic: .alltag),
                           Fact(text: "Ich bin Vegetarier", topic: .vorlieben)]
                let folder = "lösche den ordner test aufm schreibtisch"
                checks.append(("Ordner löschen ist kein Vergessen", [folder, "Lösch die Mail von Amazon", "lösche die notiz einkauf", "Lösch den Termin morgen"].allSatisfy { Memory.match($0) == nil }))
                checks.append(("Ordner trifft keine Notiz", Memory.bestMatch("den ordner test aufm schreibtisch", in: vpn) == nil))
                checks.append(("Vergiss geht weiter", Memory.match("Vergiss, dass ich Vegetarier bin") == .forget("ich Vegetarier bin") && Memory.bestMatch("ich Vegetarier bin", in: vpn)?.id == vpn[1].id))
                checks.append(("Lösch aus dem Gedächtnis geht", Memory.match("Lösche aus deinem Gedächtnis, dass ich Vegetarier bin") != nil))
                ToolBox.currentRequest = folder
                checks.append(("Notiz, Wecker, Erinnerung fragen dann", Safety.question(for: "forget_fact", input: ["text": "x"]) != nil
                    && Safety.question(for: "manage_alarms", input: ["action": "delete"]) != nil && Safety.question(for: "edit_reminder", input: ["action": "delete"]) != nil))
                ToolBox.currentRequest = "Lösch den Wecker um 7"
                checks.append(("Wecker wie bisher ohne Frage", Safety.question(for: "manage_alarms", input: ["action": "delete", "time": "07:00"]) == nil))
                #if os(macOS)
                // „Leg per Terminal einen Ordner an“: Der fehlerfreie Befehl ist der Beleg, kein Fenster
                ToolBox.currentRequest = "Leg per Terminal einen Ordner Test auf dem Schreibtisch an."; ToolBox.callsThisTurn = ["mac_shell"]
                let mkdir: JSON = ["command": "mkdir -p ~/Desktop/Test && ls -ld ~/Desktop/Test"]
                ToolBox.macChanges = 1
                checks.append(("Ordner anlegen braucht kein Fenster", !ToolBox.showsInWindow("mac_shell", mkdir) && !OskarAgent.needsVerification("Ordner ist angelegt.")))
                ToolBox.lastStepFailed = "mac_shell: Exit 1"
                checks.append(("nach Fehler wird Erfolg geprüft", OskarAgent.needsVerification("Ordner ist angelegt.")))
                ToolBox.lastStepFailed = nil
                checks.append(("App öffnen und Klicken schon", ToolBox.showsInWindow("mac_shell", ["command": "open -a Mail"]) && ToolBox.showsInWindow("mac_ui", ["action": "press"])))
                checks.append(("VPN per Skript schon", ToolBox.showsInWindow("mac_applescript", ["script": "tell application \"Tunnelblick\" to connect \"KIT\""])))
                checks.append(("Entwurf per Skript nicht", !ToolBox.showsInWindow("mac_applescript", ["script": "tell application \"Mail\" to save r"])))
                let none = "/nicht/da"
                checks.append(("Schreibtisch heißt Desktop", MacShell.realFolders("mkdir ~/Schreibtisch/Test \"$HOME/Bilder\"", home: none) == "mkdir ~/Desktop/Test \"$HOME/Pictures\""))
                checks.append(("andere Namen bleiben", MacShell.realFolders("mkdir ~/Schreibtisch2 ~/x/Bilder", home: none) == "mkdir ~/Schreibtisch2 ~/x/Bilder"))
                ToolBox.taskResult = (false, "")
                checks.append(("keine internen Texte", OskarAgent.honestFinal("Erledigt.").hasPrefix("Ich bin nicht sicher")))
                #endif
                for (name, ok) in checks { print("MAILTEST \(ok ? "ok  " : "FALSCH") | \(name)") }
                ToolBox.taskResult = nil
                if question == "nur" { exit(0) }
                let previous = ToolBox.onEvent
                var steps = 0
                ToolBox.onEvent = { e in
                    previous?(e)
                    switch e {
                    case .started(_, let name, let input):
                        steps += 1
                        print("STEP \(steps) \(name) \(input.prettyString.replacingOccurrences(of: "\n", with: " ").prefix(160))")
                    case .finished(_, let out):
                        print("  → \(out.isError ? "FEHLER " : "")\((out.content.string ?? "").replacingOccurrences(of: "\n", with: " ").prefix(220))")
                    }
                }
                ToolBox.callsThisTurn = []; ToolBox.signaturesThisTurn = []
                ToolBox.currentRequest = question
                let started = Date()
                do {
                    let answer = try await self.agent.ask(question)
                    print("ANSWER (\(steps) Schritte, \(Int(Date().timeIntervalSince(started))) s): \(answer)")
                } catch { print("NEWSFEHLER \(error.localizedDescription)") }
                exit(0)
            }
        }
        if let chat = UserDefaults.standard.string(forKey: "oskarTestReact") {
            Task {
                let out = await MacMessages.react(chat: chat, match: UserDefaults.standard.string(forKey: "oskarTestReactMatch") ?? "", emoji: "👍")
                print("REACT \(out.isError ? "FEHLER" : "ok"): \(out.content.string ?? "")")
                exit(0)
            }
        }
        if let chat = UserDefaults.standard.string(forKey: "oskarTestOpenChat") {
            Task {
                let r = await MacMessages.openChat(chat)
                switch r { case .success(let t): print("OPENCHAT ok: \(t)"); case .failure(let p): print("OPENCHAT nein: \(p.message)") }
                try? await Task.sleep(for: .milliseconds(800))
                if let wa = NSWorkspace.shared.runningApplications.first(where: { MacMessages.whatsAppIDs.contains($0.bundleIdentifier ?? "") }) {
                    print("TITLE \(MacMessages.chatTitle(pid: wa.processIdentifier) ?? "-")")
                    if let m = UserDefaults.standard.string(forKey: "oskarTestMenu") {
                        for line in await MacMessages.dumpMenu(pid: wa.processIdentifier, match: m) { print("MENU \(line)") }
                    }
                }
                exit(0)
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestResolve") != nil {
            Task {
                print("RESOLVE \(Self.expandAbbreviations("schreibe Philipp Weiß bei WA Hallo Welt"))")
                for (to, text) in [("WA Hallo Welt", "Philipp Weiß"), ("Philipp Weiß", "Hallo Welt"), ("Philipp", "Hallo Welt")] {
                    switch await MacMessages.resolve(["to": .string(to), "text": .string(text)]) {
                    case .success(let n): print("RESOLVE ok | \(to) → \(n)")
                    case .failure(let p): print("RESOLVE nein | \(to) → \(p.message)")
                    }
                }
                exit(0)
            }
        }
        if let who = UserDefaults.standard.string(forKey: "oskarTestMessage") {
            // Nur ins Eingabefeld legen, nie senden
            Task {
                let out = await MacMessages.run(["to": .string(who), "text": .string(UserDefaults.standard.string(forKey: "oskarTestMessageText") ?? "Test"), "send": false])
                print("MESSAGE \(out.isError ? "FEHLER" : "ok"): \(out.content.string ?? "")")
                exit(0)
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestSafety") != nil {
            let cases: [(String, String, JSON)] = [
                ("Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "mac_ui", ["action": "set_text", "submit": true, "text": "x"]),
                ("Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "mac_key", ["combo": "return"]),
                ("Frag Max in Signal, ob er morgen Zeit hat", "mac_key", ["combo": "return"]),
                ("Schreib Lisa, dass ich später komme, aber schick es noch nicht ab", "mac_key", ["combo": "return"]),
                ("Bereite eine Mail an Jonas als Entwurf vor", "mac_key", ["combo": "cmd+shift+d"]),
                ("Öffne WhatsApp und zeig mir den Chat mit Clemens", "mac_key", ["combo": "return"]),
                ("Lösch den Wecker um 7", "manage_alarms", ["action": "delete", "time": "07:00"]),
                ("Was steht morgen an?", "manage_alarms", ["action": "delete", "time": "07:00"]),
                ("Du musst mich nicht mehr an die JC Vergabe erinnern", "edit_reminder", ["action": "delete", "match": "JC"]),
                ("Beende Spotify", "mac_key", ["combo": "cmd+q"]),
                ("Öffne Spotify", "mac_key", ["combo": "cmd+q"]),
                ("Lösch die Datei test.txt", "mac_key", ["combo": "cmd+delete"]),
                ("Führe den Kurzbefehl Licht an aus", "run_shortcut", ["name": "Licht an"]),
            ]
            for (req, tool, input) in cases {
                ToolBox.currentRequest = req
                let q = Safety.question(for: tool, input: input)
                print("SAFETY \(q == nil ? "ohne Frage" : "FRAGT     ") | \(tool) \(input["combo"]?.string ?? input["action"]?.string ?? "") | \(req)")
            }
            for (req, label) in [("Schreib Clemens auf WhatsApp hallo", "Senden"), ("Schreib Clemens auf WhatsApp hallo", "Löschen"),
                                 ("Lösch die Mail von Amazon", "Löschen Wirklich löschen?"), ("Bestell mir das Buch", "Jetzt kaufen"),
                                 ("Schreib Max eine Mail", "Weiterleiten"), ("Leite die Mail an Max weiter", "Weiterleiten"),
                                 ("Lösch das Foto", "Bestätigen Foto löschen?"), ("Schreib Max", "Bezahlen senden")] {
                ToolBox.currentRequest = req
                print("SAFETY Taste \(Safety.coveredByRequest(label) ? "ohne Frage" : "FRAGT     ") | „\(label)“ | \(req)")
            }
            for req in ["Schreib Lisa, dass ich später komme, aber schick es noch nicht ab", "Öffne WhatsApp und zeig mir den Chat mit Clemens",
                        "Schreibe Clemens ein WhatsApp Nahcricht wo ich frage wann sein TGI Tut morgen nochmal ist", "Frag Max in Signal, ob er morgen Zeit hat",
                        "Sag Anna, dass das Meeting ausfällt", "Antworte Paul mit ja", "Was hat Clemens geschrieben?", "Lies mir die letzte Nachricht vor",
                        "Wie wird das Wetter?", "Schreib mir einen Text über Katzen", "Sag mir Bescheid, wenn es regnet", "Schreib das in meine Notizen", "Schreib Max auf WhatsApp: bin gleich da", "Teil Paul mit, dass ich krank bin", "Tipp die Nachricht an Max nur ein, ich schicke selbst", "Schick Mama ein Foto vom Hund", "Schreib eine Nachricht an Jonas, dass ich komme", "Schick mir den Link", "Mail an Frau Berg, dass der Termin steht", "Frag mich morgen nochmal"] {
                print("SAFETY senden \(Safety.requested(.send, in: req) ? "beauftragt" : "nein      ") | \(req)")
            }
            for req in ["Schrieb eine WhatsApp an clemens in der ich frage wann sein TGI Tut morgen nochmal anfängt?", "Whatsapp an Max: bin gleich da"] {
                ToolBox.currentRequest = req
                let q = Safety.question(for: "send_message", input: ["to": "Clemens", "text": "x"])
                print("SAFETY send_message \(q == nil ? "ohne Frage" : "FRAGT     ") | \(req)")
            }
            for raw in ["Task-Ergebnis erledigt: Erfolg\nApp: Telegram\nEvidence: „Bin jetzt bis ca. 17 Uhr im Office, falls jemand vorbei kommen möchte“ – das ist die letzte Nachricht im WikiQuery-Chat von Nico Hörter.",
                        "Task erledigt: Nachricht an Clemens gesendet und zugestellt.",
                        "Ergebnis: Erfolg\nBeleg: VPN ist verbunden",
                        "Morgen wird es 5 Grad.\nAm Nachmittag regnet es.",
                        "App: WhatsApp\nStatus: erledigt"] {
                print("PROSE \(OskarAgent.prose(raw).replacingOccurrences(of: "\n", with: " ⏎ "))")
            }
            for raw in ["Ich konnte leider keine Nachricht an Nils senden, da ich seine Kontaktdaten nicht finden konnte. Du könntest vielleicht nachfragen, wer in der Anfrage der Empfänger ist (Name einer Person, „bei WA“ heißt per WhatsApp). Ist er unklar, frag den Nutzer.",
                        "Erledigt. Rufe jetzt send_message mit current_chat=true auf."] {
                print("PROSE \(OskarAgent.prose(raw))")
            }
            for t in ["reagiere mit daumenrunter auf die Nachricht 16:30Uhr in der WhatsApp Gruppe Bibrunde", "Schick Hallo Welt per WhatsApp an Philipp",
                      "Wie wird das Wetter?", "Verbinde mich mit dem InvoiceFlow-Server in Termius", "Was hat Nils in WhatsApp geschrieben?", "Erinnere mich morgen an Mail"] {
                print("APPCTL \(Assistant.needsAppControl(t) ? "stark" : "lokal") | \(t)")
            }
            ToolBox.currentRequest = "Wie wird das Wetter?"
            print("SAFETY send_message \(Safety.question(for: "send_message", input: ["to": "Clemens", "text": "x"]) == nil ? "ohne Frage" : "FRAGT     ") | Wie wird das Wetter?")
            for t in ["fast versuche neu", "nochmal bitte", "Probier es noch einmal", "Versuch nicht, Max zu erreichen, sondern ruf Paul an und frag ihn nach dem Termin", "Wie spät ist es?", "Schreib Max"] {
                print("SAFETY retry \(Self.isRetry(t) ? "ja  " : "nein") | \(t)")
            }
            ToolBox.currentRequest = ""
            exit(0)
        }
        if UserDefaults.standard.string(forKey: "oskarTestDuck") != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard await SpotifyService.isAnythingPlaying() == true else { SpotifyService.log("Duck-Test: Spotify spielt nicht – übersprungen"); return }
                MusicDucker.shared.duck()
                try? await Task.sleep(for: .seconds(2.5))
                SpotifyService.log("Duck-Test: während des Sprechens \(String(describing: await MusicDucker.shared.debugVolume()))")
                MusicDucker.shared.release()
                try? await Task.sleep(for: .seconds(3))
                SpotifyService.log("Duck-Test: danach \(String(describing: await MusicDucker.shared.debugVolume()))")
            }
        }
        if UserDefaults.standard.string(forKey: "oskarTestPresence") != nil {
            Task {
                try? await Task.sleep(for: .seconds(3))
                await presence.debugCycle(awayFor: 23 * 60)
                SpotifyService.log("Willkommen-Test: \(self.lines.last?.text ?? "-")")
            }
        }
        #endif
        #endif
        #if DEBUG
        // Diagnose: „-oskarTestSituation <App>“ → Erinnerung für diese App anlegen (feuert beim nächsten Wechsel dorthin)
        if let app = UserDefaults.standard.string(forKey: "oskarTestSituation") {
            let words = UserDefaults.standard.string(forKey: "oskarTestSituationWords") ?? ""
            SpotifyService.log("Situation-Test: " + ToolBox.situationReminder(["app": .string(app), "text": .string("Test für \(app)"), "words": .string(words)]).content.prettyString)
        }
        #endif
    }

    // MARK: Ungefragtes

    /// Etwas, das OSKAR von sich aus sagen will.
    private struct Remark { let text: String; let importance: QuietCompany.Importance; let until: Date }
    @ObservationIgnored private var remarks: [Remark] = []
    @ObservationIgnored private var remarkTask: Task<Void, Never>?
    /// Spricht OSKAR gerade von sich aus? Gilt schon, während die Stimme noch gerechnet wird – `isSpeaking` erst ab dem ersten Ton.
    @ObservationIgnored private var remarking = false
    @ObservationIgnored private var nightReportTask: Task<Void, Never>?

    /// Der eine Weg für alles Ungefragte (Willkommen, Faden, Nachtbericht, Situations-Erinnerung, Ende der Gesellschaft):
    /// steht sofort im Chat und wird nacheinander gesprochen, sobald eine Lücke ist – findet sich keine, bleibt es beim Chat.
    func announce(_ text: String, _ importance: QuietCompany.Importance, spoken: String? = nil, photos: [URL] = [], speak: Bool = true, localOnly: Bool = false) {
        lines.append(.init(role: .oskar, text: text, photos: photos, localOnly: localOnly))
        guard speak, QuietCompany.shared.allows(importance) else { return }
        remarks.append(Remark(text: spoken ?? text, importance: importance, until: Date().addingTimeInterval(importance >= .due ? 60 : 20)))
        guard remarkTask == nil else { return }
        remarkTask = Task { @MainActor [weak self] in await self?.speakRemarks() }
    }

    private func speakRemarks() async {
        while !remarks.isEmpty {
            remarks.removeAll { $0.until < Date() }
            if isFree, let i = remarks.firstIndex(where: { mayRemark($0.importance) }) {
                let next = remarks.remove(at: i)
                remarking = true
                await SpeechOutput.shared.speak(next.text)
                remarking = false
            } else {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        remarkTask = nil
    }

    /// Kurzer Gruß beim Herüberkommen von einem anderen Gerät: eine Reaktion auf den Nutzer, aber auch er wartet, bis Ruhe ist.
    func greetArrival(_ text: String) async {
        for _ in 0..<40 where !isFree { try? await Task.sleep(for: .milliseconds(250)) }
        guard isFree else { return }
        remarking = true
        await SpeechOutput.shared.speak(text)
        remarking = false
    }

    /// Redet, hört und denkt gerade niemand?
    private var isFree: Bool { !isListening && isQuiet }

    /// Wie `isFree`, aber Mithören zählt nicht (im Gesprächsmodus hört er während der eigenen Antwort mit).
    private var isQuiet: Bool {
        !isBusy && !remarking && simulation == nil && !Self.cameraOpen
            && !SpeechOutput.shared.isSpeaking && !SpeechOutput.shared.isActive && !alarmRinging
    }

    /// Klingelt gerade ein Wecker? Dann nichts Ungefragtes dazwischenreden (auf iPhone und iPad klingelt das System).
    private var alarmRinging: Bool {
        #if os(macOS)
        return MacAlarms.shared.isRinging
        #else
        return false
        #endif
    }

    /// Passt Ungefragtes jetzt – und hört es der Richtige?
    private func mayRemark(_ importance: QuietCompany.Importance) -> Bool {
        guard QuietCompany.shared.allows(importance) else { return false }
        #if os(macOS)
        if PresenceWatch.shared.blocksHandsFree { return false }
        if importance < .due, Prefs.presenceOn, PresenceWatch.shared.state != .present { return false }
        #endif
        // Ist OSKAR gerade auf dem anderen Gerät, plaudert er hier nicht weiter
        return importance >= .due || !Handoff.shared.isAway
    }

    /// Nachtbericht beim ersten Kontakt am Morgen (App geöffnet, zurück am Mac). Er wird erst abgeholt, wenn wirklich
    /// Ruhe ist – vorher ist womöglich noch das Willkommen dran; sonst bleibt er bis zum nächsten Kontakt liegen.
    private func deliverNightReport() {
        nightReportTask?.cancel()
        nightReportTask = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                guard self.isFree, !self.voiceMode, self.remarks.isEmpty, self.mayRemark(.report) else { continue }
                guard let report = NightShift.shared.consumeMorningReport() else { return }
                NightShift.shared.noteUserActivity()
                self.announce(report, .report)
                return
            }
        }
    }

    // MARK: Arbeitsschritte

    #if os(macOS)
    /// Hat OSKAR für die Aufgabe andere Apps bedient, holt er sich danach wieder nach vorne –
    /// außer der Nutzer wollte gerade etwas geöffnet oder gezeigt bekommen („Öffne Spotify“, „Zeig mir die Datei“).
    static func returnToOskar(request: String) {
        let acting = ToolBox.callsThisTurn.contains { $0.hasPrefix("mac_") || $0 == "open_app" || $0 == "send_message" }
        guard acting, NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let r = request.lowercased()
        let wantsToSee = r.range(of: #"\b(öffne\w*|mach\w* .*\bauf\b|zeig\w*|starte\w*|wechsel\w*|geh\w* (zu|in)|bring\w* .*nach vorn\w*|open|show|launch|switch to)\b"#,
                                 options: .regularExpression) != nil
        if wantsToSee && !Safety.requested(.send, in: request) { return }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
    #endif

    /// Gängige Kürzel für Kanäle: „bei WA“, „per TG“, „iMsg“ …
    static func expandAbbreviations(_ text: String) -> String {
        var t = text
        for (pattern, full) in [(#"\bWA\b"#, "WhatsApp"), (#"(?i)\bwhats ?app\b"#, "WhatsApp"), (#"(?i)\bwapp\b"#, "WhatsApp"),
                                (#"\bTG\b"#, "Telegram"), (#"(?i)\bimsg\b"#, "iMessage"), (#"(?i)\bi-message\b"#, "iMessage")] {
            t = t.replacingOccurrences(of: pattern, with: full, options: .regularExpression)
        }
        return t
    }

    /// Hinweis, in welcher Sprache geantwortet werden soll – in der Zielsprache selbst formuliert (wirkt stärker).
    static func replyLanguageHint(_ lang: String) -> String {
        let code = String(lang.prefix(2))
        switch code {
        case "de": return "[Der Nutzer spricht Deutsch – antworte auf Deutsch.]"
        case "en": return "[The user is speaking English – reply in English.]"
        default:
            let name = Locale(identifier: code).localizedString(forLanguageCode: code) ?? code
            let de = Locale(identifier: "de").localizedString(forLanguageCode: code) ?? code
            return "[Der Nutzer spricht \(de) (\(name)) – antworte auf \(de).]"
        }
    }

    /// „nochmal“, „versuch es neu“, „fast, versuche neu“, „probier nochmal“, „try again“ …
    static func isRetry(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard t.count <= 45 else { return false }
        return t.range(of: #"\b(nochmal|noch mal|noch einmal|erneut|versuch\w*|probier\w*|wiederhol\w*|try again|retry|again)\b"#,
                       options: .regularExpression) != nil
    }

    /// Klingt die Antwort nach einer ausgeführten Änderung (statt nach Auskunft oder Rückfrage)?
    static func claimsDone(_ answer: String) -> Bool {
        let t = EmotionText(answer).plain.lowercased()
        guard !t.contains("?") else { return false }
        let stems = ["gelöscht", "entfernt", " raus.", " raus!", " raus,", "rausgenommen", "rausgeworfen", "angelegt", "eingetragen", "gestellt", "gesetzt",
                     "gemerkt", "gespeichert", "abgehakt", "verschoben", "geändert", "umbenannt", "gesendet", "geschickt", "hinzugefügt",
                     "erledigt", "abgesagt", "deaktiviert", "aktiviert", "ausgeschaltet", "eingeschaltet", "storniert", "aufgehoben",
                     "erinnere dich nicht mehr", "erinnere ich dich nicht mehr", "werde dich nicht mehr"]
        return stems.contains { t.contains($0) }
    }

    /// Sehr knappe Bestätigung einer ausgeführten Aktion.
    /// Knappe Bestätigung – nie zweimal hintereinander gleich (ein identisches „Läuft.“ verrät die Maschine).
    static func shortConfirmation(_ tool: String, _ input: JSON) -> String {
        Self.varied(baseConfirmation(tool, input))
    }

    private static let confirmationVariants: [String: [String]] = [
        "Läuft.": ["Läuft.", "Kommt.", "Ist an.", "Spielt jetzt.", "Bitte schön."],
        "Erledigt.": ["Erledigt.", "Ist gemacht.", "Fertig.", "Gemacht."],
        "Gemerkt.": ["Gemerkt.", "Hab ich mir gemerkt.", "Notiert."],
        "Erinnerung gesetzt.": ["Erinnerung gesetzt.", "Ich erinnere dich.", "Steht drin."],
        "Termin eingetragen.": ["Termin eingetragen.", "Steht im Kalender.", "Eingetragen."],
        "Pausiert.": ["Pausiert.", "Pause.", "Angehalten."],
        "Läuft weiter.": ["Läuft weiter.", "Geht weiter."],
        "Nächster Song.": ["Nächster Song.", "Weiter.", "Nächster."],
        "Geöffnet.": ["Geöffnet.", "Ist offen.", "Bitte."],
        "Wecker gestellt.": ["Wecker gestellt.", "Wecker steht."],
        "Gesendet.": ["Gesendet.", "Ist raus.", "Abgeschickt."],
    ]
    private static var recentConfirmations: [String] = []
    /// Alle festen Bestätigungen (für die vorab erzeugten Sätze der eigenen Stimme).
    static var allConfirmations: [String] {
        var all = Set(confirmationVariants.values.flatMap { $0 })
        all.formUnion(["Gemerkt.", "Vergessen.", "Hier ist es.", "Verschoben.", "Abgehakt.", "Gelöscht.", "Geändert.",
                       "Lautstärke angepasst.", "Vorheriger Song.", "Wecker gelöscht.", "Navigation gestartet.", "Auf der Karte.",
                       "Kurzbefehl ausgeführt.", "Ich melde mich dann.", "Ich bin da, wenn du mich brauchst."])
        // Häufigste zuerst – die sind dann als Erstes fertig
        let first = ["Läuft.", "Erledigt.", "Ist gemacht.", "Kommt.", "Pausiert.", "Gemerkt.", "Erinnerung gesetzt."]
        return first + all.subtracting(first).sorted()
    }

    /// Eine Variante wählen, die zuletzt nicht vorkam.
    static func varied(_ base: String) -> String {
        guard let options = confirmationVariants[base] else { return base }
        let fresh = options.filter { !recentConfirmations.suffix(2).contains($0) }
        let pick = (fresh.isEmpty ? options : fresh).randomElement() ?? base
        recentConfirmations.append(pick)
        if recentConfirmations.count > 6 { recentConfirmations.removeFirst() }
        return pick
    }

    private static func baseConfirmation(_ tool: String, _ input: JSON) -> String {
        let action = input["action"]?.string ?? ""
        switch tool {
        case "create_reminder": return "Erinnerung gesetzt."
        case "edit_reminder":
            return ["rename": "Umbenannt.", "reschedule": "Verschoben.", "complete": "Abgehakt.", "delete": "Gelöscht."][action] ?? "Geändert."
        case "create_calendar_event": return "Termin eingetragen."
        case "play_music": return "Läuft."
        case "music_control":
            return ["pause": "Pausiert.", "resume": "Läuft weiter.", "next": "Nächster Song.",
                    "previous": "Vorheriger Song.", "volume": "Lautstärke angepasst."][action] ?? "Erledigt."
        case "manage_alarms":
            return ["set": "Wecker gestellt.", "change": "Wecker geändert.", "delete": "Wecker gelöscht.",
                    "enable": "Wecker an.", "disable": "Wecker aus.", "safewake_on": "SafeWake an.", "safewake_off": "SafeWake aus.",
                    "briefing_on": "Briefing an.", "briefing_off": "Briefing aus.", "stop_followups": "Nachwecker gestoppt."][action] ?? "Erledigt."
        case "remember_fact": return "Gemerkt."
        case "rewind": return "Hier ist es."
        case "replace_pointed_text": return action == "undo" ? "Zurückgeholt." : "Ersetzt."
        case "send_message": return "Gesendet."
        case "phone_call": return "Ich rufe an."
        case "create_file": return "Die Datei ist fertig."
        case "video": return "Der Film ist fertig."
        case "video_effect": return "Der Effekt ist gebaut."
        case "own_tool": return "Erledigt."
        case "photos": return action == "export" ? "Die Fotos liegen im Ordner." : "Hier sind sie."
        case "creation": return ["make": "Hier ist es.", "change": "Ist geändert.", "enter": "Ist eingetragen.", "start": "Läuft.", "stop": "Ist angehalten.", "close": "Ist weg.", "undo": "Ist wieder wie vorher."][action] ?? "Bitte."
        case "situation_reminder": return ["delete": "Gelöscht.", "list": "Hier sind sie."][action] ?? "Ich melde mich dann."
        case "forget_fact": return "Vergessen."
        case "navigate": return "Navigation gestartet."
        case "show_places": return "Auf der Karte."
        case "open_app", "open_url", "mac_apps": return "Geöffnet."
        case "run_shortcut": return "Kurzbefehl ausgeführt."
        case "mac_files": return ["reveal": "Im Finder gezeigt.", "open": "Geöffnet."][action] ?? "Erledigt."
        case "mac_notes": return ["create": "Notiz angelegt.", "append": "Notiz ergänzt.", "show": "Notiz geöffnet."][action] ?? "Erledigt."
        default: return "Erledigt."
        }
    }

    /// Direktweg ausführen und als Arbeitsschritt im Verlauf zeigen.
    /// Ist der Kamera-Fernauslöser offen (iPhone) oder telefoniert OSKAR gerade (Mac)? Dann spricht OSKAR nicht und das Gespräch pausiert.
    static var cameraOpen: Bool {
        #if os(iOS)
        return CameraRemote.shared.isOpen
        #else
        return CallSession.shared.isActive
        #endif
    }

    private static func direct(_ tool: String, _ input: JSON, _ work: () async -> String) async -> String {
        var text = ""
        await ToolBox.report(tool, input) {
            text = await work()
            return text.hasPrefix("Fehler") ? .error(text) : .text(text)
        }
        SwarmSignal.shared.gesture(text.hasPrefix("Fehler") ? .failed : .done)
        return text
    }

    /// Vorbereitete Bestätigungen der laufenden gesprochenen Anfrage (Wortlaut steht fest, der Ton wird schon berechnet).
    private var readyReply: (done: String, opened: String)?
    /// Hat die Anfrage am Mac bisher nur Apps geöffnet?
    private var onlyOpened = true

    /// Beim ersten Handgriff am Mac die einfache Erfolgsmeldung vorladen – meistens passt sie.
    private func preloadReply(_ tool: String, _ input: JSON) {
        guard ToolBox.quickReply != nil, OskarAgent.actingTools.contains(tool) else { return }
        let reading = ToolBox.readsWindow(tool, input) || input["action"]?.string == "list"
        guard !reading else { return }
        let opens = tool == "open_app" || (tool == "mac_apps" && input["action"]?.string == "open")
        if !opens { onlyOpened = false }
        if readyReply == nil { readyReply = (Self.varied("Erledigt."), Self.varied("Geöffnet.")) }
        if let r = readyReply { SpeechOutput.shared.preload(onlyOpened ? r.opened : r.done) }
    }

    private func record(_ event: ToolBox.Event) {
        switch event {
        case .started(let id, let name, let input):
            preloadReply(name, input)
            lines.append(.init(role: .tool, text: name, id: id, step: ToolStep(name: name, input: input)))
        case .finished(let id, let out):
            guard let i = lines.lastIndex(where: { $0.id == id }), var step = lines[i].step else { return }
            let text = out.content.string
                ?? (out.content.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
            step.result = text.count > 2000 ? String(text.prefix(2000)) + " …" : text
            step.state = text.hasPrefix("Rückfrage nötig") ? .needsInfo
                : !out.isError ? .done : text.hasPrefix("Abgebrochen: Der Nutzer") || text.hasPrefix("Nicht ausgeführt: Der Nutzer möchte") ? .denied : .failed
            step.duration = Date().timeIntervalSince(step.started)
            lines[i].step = step
        }
    }

    // MARK: Lernen durch Vorführen

    #if os(macOS)
    /// Steuert Zuschauen und Nachmachen. nil = nicht zuständig.
    private func demoTurn(_ text: String, speak: Bool) async -> String? {
        let demo = Demonstrator.shared
        let t = text.lowercased()
        if demo.playing != nil, t.range(of: #"\b(stopp?|halt|anhalten|abbrechen|hör auf)\b"#, options: .regularExpression) != nil {
            demo.stopPlayback = true
            return await say("Okay, ich halte an.", speak)
        }
        if demo.isRecording {
            if t.range(of: #"\b(abbrechen|vergiss es|cancel)\b"#, options: .regularExpression) != nil {
                cancelDemo()
                return await say("Okay, verworfen – ich habe mir nichts gemerkt.", speak)
            }
            if let r = text.range(of: #"(?i)\b(?:das |es )?(?:heißt|heisst|nenn(?:e)? (?:es|das|ihn))\s+"#, options: .regularExpression) {
                demo.name = Self.cleanTopic(String(text[r.upperBound...]))
                if t.range(of: #"\b(fertig|das war'?s|done)\b"#, options: .regularExpression) == nil {
                    return await say("Alles klar, der Ablauf heißt „\(demo.name ?? "")“. Ich schaue weiter zu.", speak)
                }
            }
            if t.range(of: #"\b(fertig|das war'?s|das wars|done|finished|that'?s it|ende|stopp?)\b"#, options: .regularExpression) != nil {
                return await finishDemo(speak: speak)
            }
            return await say("Ich schaue noch zu (\(demo.steps.count) Schritte bisher). Sag „fertig“, wenn du durch bist.", speak)
        }
        if let topic = Self.demoStart(text) { return await startDemo(topic, speak: speak) }
        if let r = Routines.match(text) { return await runRoutine(r, request: text, speak: speak) }
        return nil
    }

    /// „Ich zeig dir, wie man die Zeiterfassung macht“ → „Zeiterfassung“; „Schau mir zu“ → ""; sonst nil.
    static func demoStart(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: #"(?i)\bich (?:zeig|zeige|führ|führe|demonstrier|demonstriere) dir(?: mal| jetzt| kurz)*,? wie (?:man |ich |du |das )?"#,
                           options: .regularExpression) {
            return cleanTopic(String(t[r.upperBound...]))
        }
        if let r = t.range(of: #"(?i)\b(?:let me show you|i'?ll show you) how (?:to )?"#, options: .regularExpression) {
            return cleanTopic(String(t[r.upperBound...]))
        }
        let plain = #"(?i)^(?:oskar,?\s*)?(?:schau (?:mir )?(?:mal )?(?:kurz )?zu|pass auf,? ich zeig(?:e)? dir (?:was|etwas|mal was)|lern(?:e)? (?:mal )?(?:von mir|durch zuschauen|durch vorführen)|ich (?:führ|führe) dir (?:mal )?(?:was|etwas) vor|watch me|let me show you)\b"#
        if t.range(of: plain, options: .regularExpression) != nil {
            if let r = t.range(of: #"(?i)\b(?:wie (?:man |ich )?)"#, options: .regularExpression) { return cleanTopic(String(t[r.upperBound...])) }
            return ""
        }
        return nil
    }

    static func cleanTopic(_ s: String) -> String {
        var t = s.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,„“\"'"))
        t = t.replacingOccurrences(of: #"(?i)\s+(macht|mache|machst|geht|funktioniert|works|is done)$"#, with: "", options: .regularExpression)
        var words = t.split(separator: " ").map(String.init)
        // „… meine Spesen einreiche“ → „Spesen einreichen“: Verb am Ende (klein, hinter einem Nomen) in die Grundform
        if words.count >= 2, let last = words.last, last.first?.isLowercase == true,
           words.dropLast().contains(where: { $0.first?.isUppercase == true }) {
            var v = last
            if v.hasSuffix("st") { v = String(v.dropLast(2)) + "en" }
            else if v.hasSuffix("et") || v.hasSuffix("t") { v = String(v.dropLast(v.hasSuffix("et") ? 2 : 1)) + "en" }
            else if v.hasSuffix("e") { v += "n" }
            words[words.count - 1] = v
        }
        t = words.joined(separator: " ")
        t = t.replacingOccurrences(of: #"(?i)^(die|den|das|der|meine|meinen|meinem|the|my)\s+"#, with: "", options: .regularExpression)
        guard !t.isEmpty else { return "" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    private func say(_ reply: String, _ speak: Bool) async -> String {
        lines.append(.init(role: .oskar, text: reply))
        if speak { await SpeechOutput.shared.speak(reply) }
        return reply
    }

    private func startDemo(_ topic: String, speak: Bool) async -> String {
        let demo = Demonstrator.shared
        do { try demo.start(name: topic.isEmpty ? nil : topic) } catch { return await say(error.localizedDescription, speak) }
        QuietCompany.shared.end()
        demo.onFinish = { [weak self] in Task { @MainActor in _ = await self?.finishDemo(speak: true) } }
        demo.onCancel = { [weak self] in Task { @MainActor in self?.cancelDemo() } }
        let reply = topic.isEmpty
            ? "Okay, ich schaue zu. Mach es einfach vor – wenn du durch bist, klick oben auf „Fertig“ oder sag „fertig“."
            : "Okay, zeig mir, wie „\(topic)“ geht. Ich schaue zu – klick oben auf „Fertig“, wenn du durch bist."
        return await say(reply, speak)
    }

    func finishDemo(speak: Bool) async -> String {
        let demo = Demonstrator.shared
        guard demo.isRecording else { return "" }
        let name = demo.name
        let steps = demo.stop()
        guard !steps.isEmpty else {
            return await say("Ich habe nichts gesehen, was ich nachmachen könnte – keine Klicks oder Eingaben in anderen Apps.", speak)
        }
        status = "Lerne den Ablauf …"
        let routine = await DemoLearner.generalize(steps, name: name)
        status = ""
        Routines.save(routine)
        var reply = "Gelernt: „\(routine.name)“ mit \(steps.count) Schritten. Sag einfach „\(routine.name)“, dann mache ich es nach."
        if !routine.params.isEmpty {
            reply += " Veränderlich: " + routine.params.map { "\($0.name) (diesmal „\($0.example)“)" }.joined(separator: ", ")
                + " – das kannst du beim Aufruf mitsagen."
        }
        if steps.contains(where: { $0.kind == .secret }) {
            reply += " Dein Passwort habe ich nicht mitgeschrieben – das gibst du beim Nachmachen selbst ein."
        }
        return await say(reply, speak)
    }

    func cancelDemo() {
        Demonstrator.shared.cancel()
    }

    private func runRoutine(_ r: Routine, request: String, speak: Bool) async -> String {
        status = "Mache „\(r.name)“ nach …"
        let values = await DemoLearner.values(for: r, request: request)
        let text = await Self.direct("learned_routine", ["action": "run", "name": .string(r.name)]) {
            await RoutinePlayer.run(r, values: values)
        }
        status = ""
        return await say(text, speak)
    }
    #endif

    // MARK: Text & Sprache

    @discardableResult
    func send(_ text: String, speak: Bool = true) async -> String? {
        NightShift.shared.noteUserActivity()
        #if os(macOS)
        // Solange ein Wecker klingelt, gilt „Stopp“ oder „noch 5 Minuten“ ihm – vor Musik, Gespräch und allem anderen
        if let r = MacAlarms.shared.handle(text) {
            Handoff.shared.userIsHere()
            lines.append(.init(role: .user, text: text))
            lines.append(.init(role: .oskar, text: r.reply))
            // Gleich danach spricht das Briefing
            if speak, !r.briefing { await SpeechOutput.shared.speak(r.reply) }
            return r.reply
        }
        #endif
        let reply = await sendTurn(text, speak: speak)
        NightShift.shared.noteUserActivity()
        // Erster Kontakt am Morgen: nach der Antwort kurz berichten, was nachts geschafft wurde
        if reply != nil, !interrupting, !Task.isCancelled, isFree || (voiceTurn && isQuiet), mayRemark(.report),
           let report = NightShift.shared.consumeMorningReport() {
            lines.append(.init(role: .oskar, text: report))
            if speak {
                remarking = true
                await SpeechOutput.shared.speak(report)
                remarking = false
                // Ins Wort gefallen wurde dem Bericht, nicht der Antwort – sonst stünde er im Verlauf des Modells als Antwort
                if interrupting { interruptedAt = nil }
            }
        }
        return reply
    }

    private func sendTurn(_ text: String, speak: Bool) async -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        lines.append(.init(role: .user, text: text))
        // „Komm mit aufs Handy“ / „geh auf den Mac“ – vor `userIsHere`, sonst riefe er sich erst zurück
        if simulation == nil, let reply = await Handoff.shared.command(text, speak: speak) { return reply }
        Handoff.shared.userIsHere()
        #if os(macOS)
        // „Synchronisiere mit dem iPhone“ – ohne Modell, die iPhone-Synchronisierung von Apple braucht es dafür nicht
        if simulation == nil, !isBusy, PhoneSync.isRequest(text) {
            isBusy = true; status = "Verbinde mit dem iPhone …"
            SwarmSignal.shared.mode = .thinking
            let reply = await PhoneSync.run().replacingOccurrences(of: "Fehler: ", with: "")
            isBusy = false; status = ""
            SwarmSignal.shared.mode = .idle
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Öffne auf dem iPhone Karten und such nach …“ in einem Zug; klappt nur das Suchfeld nicht, übernimmt das Modell
        if simulation == nil, !isBusy, PhoneHand.isAvailable, let wish = PhoneIntent.search(text) {
            isBusy = true; status = "Suche auf dem iPhone …"
            SwarmSignal.shared.mode = .thinking
            ToolBox.currentRequest = text
            var reply: String?
            await ToolBox.report("iphone", ["action": "search", "app": .string(wish.app), "text": .string(wish.query)]) {
                let r = await PhoneHand.shared.searchDirectly(app: wish.app, query: wish.query, english: PhoneIntent.english(text))
                reply = r.reply
                return r.output
            }
            isBusy = false; status = ""
            SwarmSignal.shared.mode = .idle
            if let reply {
                lines.append(.init(role: .oskar, text: reply))
                if speak { await SpeechOutput.shared.speak(reply) }
                return reply
            }
        }
        #endif
        // „Nochmal“ nach einem Direktbefehl („Spiele …“, Timer, Wecker): denselben Befehl erneut ausführen.
        // Direktbefehle laufen ohne Modell – das Modell wüsste sonst nicht, was gemeint ist.
        // Nur bei bloßem „nochmal“ (höchstens drei Wörter) – „nochmal, aber lauter“ geht ans Modell.
        if Self.isRetry(text), text.split(separator: " ").count <= 3, let prev = lastDirect, Date().timeIntervalSince(prev.at) < 1800 {
            text = prev.text
        }
        // Simulation läuft: alles geht an die Rolle – keine Werkzeuge, nichts wird ausgeführt
        if let sim = simulation {
            return await simulationTurn(sim, text, speak: speak)
        }
        #if os(macOS)
        // Lernen durch Vorführen: zuschauen, Ablauf nachmachen
        if let reply = await demoTurn(text, speak: speak) { return reply }
        // „Mach das rückgängig“ direkt nach einer Ersetzung – ohne Modell, aber über denselben Werkzeugweg
        if PointContext.shared.canUndo, Deixis.asksUndo(text) {
            lastDirect = nil
            let reply = (await ToolBox.run("replace_pointed_text", input: ["action": "undo"])).content.string ?? "Das hat nicht geklappt."
            // Hat es nicht geklappt, steht darunter der alte Text zum Kopieren – vorgelesen wird nur der Grund
            guard let old = PointContext.shared.keptOriginal else { return await copilotReply(reply, speak) }
            return await copilotReply("\(reply)\n\nDer alte Text zum Kopieren:\n\(old)", speak, spoken: reply, localOnly: true)
        }
        // „Wo war ich?“ – lokal aus Rewind beantwortet, ohne Modell (beim Mitschauen ist der Schritt dort gemeint)
        if !CopilotSession.shared.active, let reply = await ThreadResume.shared.reply(to: text) {
            return await copilotReply(reply, speak, localOnly: true)
        }
        #endif
        // Mitschauen starten/beenden („begleite mich bei den Hausaufgaben“, „hör auf zuzuschauen“)
        if let reply = await copilotCommand(text, speak: speak) { return reply }
        // „Leiste mir Gesellschaft“ / „Ich bin fertig“ → stille Gesellschaft beginnen bzw. beenden
        if let reply = QuietCompany.shared.handle(text) { return await copilotReply(reply, speak) }
        // Nachtschicht: „Kümmer dich heute Nacht um …“, „Was hast du heute Nacht geschafft?“
        // `previous` ist die vorige Nutzerzeile – darauf bezieht sich ein bloßes „kümmer dich heute Nacht drum“
        if let reply = NightShift.shared.handle(text, previous: lines.dropLast().last { $0.role == .user }?.text) {
            return await copilotReply(reply, speak)
        }
        // „Tafel weg“, „wisch die Tafel“, „schreib „…“ an die Tafel“
        if let reply = boardTurn(text) { return reply }
        // „Bau mir eine App, um …“, „mach das zu“, „rückgängig“ – rund um OSKARs Werke
        if let reply = await creationTurn(text, speak: speak) { return reply }
        // „Kann ich mit Luna reden?“ / „Luna, …“ / „zurück zu OSKAR“ → andere Persona übernimmt (Modell, Stimme, Wolke)
        if let p = Personas.requested(in: text) { switchPersona(to: p.id) }
        // „Lass uns reden“ → Gesprächsmodus
        if Self.startsConversation(text) {
            #if os(macOS)
            if PresenceWatch.shared.blocksHandsFree { startConversation(); return nil } // lehnt mit Hinweis ab
            #endif
            let reply = Prefs.language.hasPrefix("en") ? "Sure, I'm listening. Say “thanks, that's all” when you're done."
                                                       : "Klar, ich höre zu. Sag einfach „Danke, das war's“, wenn du fertig bist."
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            startConversation()
            return reply
        }
        // „Lass uns ein Vorstellungsgespräch üben“ → Simulation
        if let m = RolePlay.match(text) {
            await startSimulation(title: m.title, scenario: m.scenario, language: m.language, speak: speak)
            return nil
        }
        // Ab hier: Direktbefehle ohne Modell – merken, damit „nochmal“ sie wiederholen kann
        lastDirect = (text, Date())
        // „Weck mich um 7 auf dem iPhone“: am Mac an das gekoppelte iPhone geben, am iPhone ist es einfach hier gemeint
        let place = AlarmPlace.split(text)
        if place.phone {
            #if os(macOS)
            isBusy = true
            status = "Frage dein iPhone …"
            var forPhone: String?
            if AlarmControl.matchTimer(place.rest) != nil || AlarmControl.matchEdit(place.rest) != nil || AlarmControl.matchSet(place.rest) != nil {
                let action = AlarmControl.matchTimer(place.rest) == nil ? AlarmControl.matchEdit(place.rest)?.action ?? "set" : "set"
                forPhone = await Self.direct("manage_alarms", ["action": .string(action), "device": "iphone"]) { await PhoneAlarms.shared.handle(place.rest) ?? "" }
            }
            isBusy = false
            status = ""
            if let reply = forPhone, !reply.isEmpty {
                lines.append(.init(role: .oskar, text: reply))
                if speak { await SpeechOutput.shared.speak(reply) }
                return reply
            }
            #else
            if UIDevice.current.userInterfaceIdiom == .phone,
               AlarmControl.matchTimer(place.rest) != nil || AlarmControl.matchEdit(place.rest) != nil || AlarmControl.matchSet(place.rest) != nil { text = place.rest }
            #endif
        }
        // „Stopp die Nachwecker“ direkt ausführen
        if AlarmControl.matchesStop(text) {
            let reply = await Self.direct("manage_alarms", ["action": "stop_followups"]) { AlarmControl.stopFollowUps() }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Timer auf 8 Minuten“ / „Weck mich in 20 Minuten“ – Uhrzeit selbst ausrechnen, nicht vom Modell
        if let req = AlarmControl.matchTimer(text) {
            #if os(macOS)
            let after = "in \(req.short)"   // läuft sekundengenau
            #else
            let after = "in \(req.minutes) min"
            #endif
            let reply = await Self.direct("manage_alarms", ["action": "set", "time": .string(after)]) { await AlarmControl.runTimer(req) }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // Eindeutige Änderungen an Weckern direkt ausführen („SafeWake beim Wecker um 7 aus“, „nenn ihn Frühschicht“ …)
        #if os(macOS)
        let edit = AlarmControl.matchEdit(text).flatMap { MacAlarms.shared.forbids($0.action, time: $0.time) ? nil : $0 }
        #else
        let edit = AlarmControl.matchEdit(text)
        #endif
        if let e = edit {
            let reply = AlarmControl.confirm(await Self.direct("manage_alarms", ["action": .string(e.action), "time": .string(e.time ?? "")]) {
                await AlarmControl.run(action: e.action, time: e.time, repeatRule: e.repeatRule,
                                       date: e.date, label: e.label, newTime: e.newTime)
            })
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Stell mir einen Wecker für morgen um 9“ direkt ausführen – zuverlässig ohne Modell
        if let req = AlarmControl.matchSet(text) {
            let reply = await Self.direct("manage_alarms", ["action": "set", "time": .string(req.time)]) { await AlarmControl.runSet(req) }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        // „Merk dir …“ / „Vergiss …“ direkt ausführen – kurze Bestätigung
        if let mem = Memory.match(text) {
            let memInput: JSON = { switch mem { case .remember(let t), .forget(let t): return ["text": .string(t)] } }()
            let memTool = { if case .remember = mem { return "remember_fact" } else { return "forget_fact" } }()
            let reply = await Self.direct(memTool, memInput) { Memory.run(mem) }
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) } else {
                SwarmSignal.shared.feel(.zuneigung, hold: 4)
                SwarmSignal.shared.pulse(0.5)
            }
            return reply
        }
        #if os(iOS)
        // Kamera-Fernauslöser: „mach ein Foto“, „Selbstauslöser in 5 Sekunden“, „Video starten“ … direkt ausführen.
        // Steht vor den Musikbefehlen, damit „Stopp“ bei laufendem Video das Video beendet.
        let camera = CameraRemote.shared
        if let cmd = CameraCommand.match(text, cameraOpen: camera.isOpen, recording: camera.isRecording) {
            let reply = await Self.direct("camera", cmd.toolInput) { await camera.run(cmd) }
            lines.append(.init(role: .oskar, text: reply))
            if speak && !camera.isOpen { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        #endif
        // Eindeutige Musikbefehle direkt ausführen – ohne Modell und ohne Kommentar
        if let cmd = MusicCommand.match(text) {
            isBusy = true
            status = "♪"
            defer { isBusy = false; status = "" }
            SwarmSignal.shared.mode = .idle
            let (tool, toolInput): (String, JSON) = {
                switch cmd {
                case .play(let q): return ("play_music", ["query": .string(q)])
                case .control(let a): return ("music_control", ["action": .string(a)])
                }
            }()
            var problem: String?
            await ToolBox.report(tool, toolInput) {
                problem = await cmd.run()
                return problem.map { .error($0) } ?? .text("Erledigt.")
            }
            SwarmSignal.shared.gesture(problem == nil ? .done : .failed)
            if let problem {
                lines.append(.init(role: .system, text: problem))
                if speak { await SpeechOutput.shared.speak(problem) }
                return problem
            }
            // Ganz knapp bestätigen, was passiert ist.
            let done = Self.shortConfirmation(tool, toolInput)
            lines.append(.init(role: .oskar, text: done))
            if speak { await SpeechOutput.shared.speak(done) }
            return done
        }
        // Beim Mitschauen: Fragen zum Gesehenen („ist das richtig?“, „und jetzt?“) beantwortet der Blick aufs aktuelle Bild
        if CopilotSession.shared.active, CopilotSession.isLookRequest(text) {
            return await copilotAsk(text, speak: speak, echo: false)
        }
        // Kein Direktbefehl → „nochmal“ meint ab jetzt die Modell-Aufgabe (lastTask)
        lastDirect = nil
        isBusy = true
        status = "Denke nach …"
        SwarmSignal.shared.mode = .thinking
        let firstLine = lines.count
        var finalAnswer = ""
        // Vorlesen, während die Antwort entsteht (keine Füllwörter wie „Hm, gute Frage“)
        let streaming = speak && Prefs.streamSpeech
        let spokenRequest = voiceTurn
        if streaming { SpeechOutput.shared.beginStream() }
        let stream = SpeechOutput.shared.currentStream
        defer {
            // Direktbefehl ohne Vorlesen o. Ä.: angefangene Ausgabe nicht offen lassen
            if streaming { SpeechOutput.shared.endStream(stream) }
            isBusy = false; status = ""
            // Aus längeren oder holprigen Abläufen lernen (im Hintergrund, blockiert nichts).
            let steps = lines[min(firstLine, lines.count)...].compactMap(\.step)
            if Lessons.worthLearning(steps) {
                let task = text, answer = finalAnswer
                Task { await Lessons.learn(task: task, steps: steps, answer: answer) }
            }
        }
        do {
            ToolBox.callsThisTurn = []
            ToolBox.signaturesThisTurn = []
            #if os(macOS)
            agent.forgetPointed() // gezeigter Bildschirminhalt galt nur für die Frage davor
            #endif
            Secrets.newTurn()
            // „Nochmal“, „versuch's neu“: die vorige Aufgabe meinen – sonst hält das Modell sie für erledigt und rät.
            // Abkürzungen ausschreiben („WA“ → WhatsApp), damit das Modell Empfänger und Kanal nicht verwechselt
            let text = Self.expandAbbreviations(text)
            var task = text
            // Sprache des Nutzers immer ausdrücklich nennen – die Anweisungen sind deutsch, ohne Hinweis antwortet das
            // Modell sonst auf Deutsch, auch wenn man es auf Englisch anspricht. Gesprochen: was die Erkennung gehört hat;
            // getippt: am Text erkannt.
            let spoken = SpeechInput.shared.detectedLanguage.flatMap { det -> String? in
                guard !SpeechInput.shared.detectedFor.isEmpty,
                      text.lowercased().hasPrefix(SpeechInput.shared.detectedFor.lowercased().prefix(20)) else { return nil }
                return det
            }
            let userLang = spoken ?? (text.count >= 8 ? SpeechOutput.detectLanguage(text, fallback: Prefs.language) : nil)
            if let lang = userLang { task += "\n" + Self.replyLanguageHint(lang) }
            // Gesprochen und deutsch: einfache Erfolge am Mac sofort mit der vorgeladenen Meldung bestätigen
            readyReply = nil; onlyOpened = true
            SpeechOutput.shared.discardPreloaded()
            ToolBox.quickReply = speak && (userLang ?? Prefs.language).hasPrefix("de") ? { [weak self] in
                guard let self, let r = self.readyReply else { return "Erledigt." }
                return self.onlyOpened ? r.opened : r.done
            } : nil
            defer { ToolBox.quickReply = nil; readyReply = nil; SpeechOutput.shared.discardPreloaded() }
            #if os(macOS)
            // „Schick hinterher …“ ohne Empfänger → an wen zuletzt geschrieben wurde
            if let last = MacMessages.lastRecipient, Date().timeIntervalSince(last.at) < 1800,
               text.lowercased().range(of: #"\b(schick|schreib|send|antwort)\w*"#, options: .regularExpression) != nil {
                task += "\n[Kontext: Zuletzt hast du per \(last.app) an \(last.name) geschrieben. Nennt die Anfrage keinen anderen Empfänger, ist \(last.name) gemeint – nutze send_message.]"
            }
            #endif
            if let prev = lastTask, Self.isRetry(text) {
                task = "\(text)\n[Gemeint ist die vorige Aufgabe – mach sie jetzt erneut und vollständig: „\(prev)“]"
                ToolBox.currentRequest = prev + " – " + text
            } else {
                ToolBox.currentRequest = text
                lastTask = text
            }
            #if os(macOS)
            // „Was ist das?“, „Mach das kürzer“: Markierung bzw. Element unter der Maus mitgeben – nur bei zeigenden Fragen.
            // Immer aufrufen (setzt die Ersetzen-Erlaubnis der vorigen Anfrage zurück) und nie in currentRequest/lastTask/Protokoll.
            if let shown = await PointContext.shared.note(for: text) { task += "\n" + shown }
            #endif
            if let open = await CreationTool.context(for: text) { task += "\n" + open }
            SwarmBoard.shared.beginTurn()
            if let board = BoardGuide.context { task += "\n" + board }
            AlarmControl.setThisTurn = []
            AgentJournal.task(text)
            let assistant = agent
            ToolBox.pendingPersona = nil
            // Hat das Modell switch_persona gerufen, wird ab da nichts mehr von der alten Persona vorgelesen
            let speech: ((String) -> Void)? = streaming ? { t in if ToolBox.pendingPersona == nil, !Self.cameraOpen { SpeechOutput.shared.appendStream(t) } } : nil
            let run = Task { @MainActor in
                var a = try await assistant.ask(task, voice: spokenRequest, onSpeech: speech)
                // Andere Persona gewünscht → sofort und kommentarlos wechseln, sie beantwortet dieselbe Anfrage
                if let id = ToolBox.pendingPersona {
                    ToolBox.pendingPersona = nil
                    self.switchPersona(to: id)
                    a = try await assistant.ask(task, voice: spokenRequest, onSpeech: speech)
                    ToolBox.pendingPersona = nil
                }
                return a
            }
            askTask = run
            defer { askTask = nil }
            var answer = try await run.value
            defer { AgentJournal.answer(answer) }
            // Behauptet das Modell, einen Wecker bearbeitet zu haben, ohne das Werkzeug zu benutzen? Dann nachhaken.
            let aboutAlarm = text.lowercased().contains("wecker") || text.lowercased().contains("weck mich")
            if aboutAlarm, !ToolBox.callsThisTurn.contains("manage_alarms"), !answer.contains("?") {
                SpotifyService.log("Wecker-Antwort ohne Werkzeugaufruf – frage nach")
                answer = try await agent.ask("Du hast das noch nicht ausgeführt. Benutze jetzt wirklich das Werkzeug manage_alarms für meinen Wunsch: \(text)")
                if !ToolBox.callsThisTurn.contains("manage_alarms") {
                    answer = "Das hat leider nicht geklappt – ich konnte den Wecker nicht bearbeiten. Du findest alle Wecker im Morning Briefing."
                }
            }
            // Behauptet die Antwort, etwas erledigt zu haben („sind raus“, „gelöscht“, „angelegt“), obwohl in dieser
            // Anfrage kein einziges Werkzeug lief? Dann ist nichts passiert → einmal nachhaken, sonst ehrlich sagen.
            if ToolBox.callsThisTurn.isEmpty, !BoardScript.contains(answer), Self.claimsDone(answer), !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") {
                SpotifyService.log("Erledigt behauptet, aber kein Werkzeug benutzt – hake nach")
                answer = try await agent.ask("""
                [System: Du hast geantwortet, als wäre etwas erledigt („\(answer.prefix(120))“), aber in dieser Anfrage wurde kein \
                Werkzeug aufgerufen – es ist also NICHTS passiert. Führe es jetzt wirklich mit dem passenden Werkzeug aus (erst \
                nachsehen, z. B. list, dann ändern). Ist keine Aktion nötig, sag das ehrlich, ohne „erledigt“ zu behaupten.]
                Meine Anfrage war: \(text)
                """)
                if ToolBox.callsThisTurn.isEmpty, Self.claimsDone(answer) {
                    answer = "Moment – das habe ich noch nicht wirklich erledigt, es wurde nichts geändert. Sag es mir bitte noch einmal etwas genauer."
                }
            }
            // Immer ausformuliert antworten – nie „Task-Ergebnis: … / App: … / Evidence: …“
            answer = OskarAgent.prose(answer)
            #if os(macOS)
            Self.returnToOskar(request: text)
            #endif
            // Nennt das Modell eine andere Uhrzeit als die tatsächlich gestellte? Dann die echte ansagen.
            answer = AlarmControl.checkedAnswer(answer)
            backendLabel = agent.lastBackend?.rawValue ?? ""
            // Antwortet das Modell nur mit „[still]“ oder gar nichts: selbst ganz knapp bestätigen, was getan wurde.
            if EmotionText(answer).plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !BoardScript.contains(answer)
                || answer.trimmingCharacters(in: .whitespacesAndNewlines) == "Erledigt." {
                let last = lines[min(firstLine, lines.count)...].compactMap(\.step).last { $0.state == .done }
                // Schon vorgeladen → genau diesen Wortlaut nehmen, dann ist er sofort zu hören
                answer = last?.name == "task_result" && readyReply != nil ? readyReply!.done : last.map { Self.shortConfirmation($0.name, $0.input) } ?? "Erledigt."
            }
            finalAnswer = answer
            Humanity.noteAnswer(answer)
            TasteProfile.noteTurn(text)
            // Bestätigter Erfolg an einer App → merken, wofür diese App genutzt wird (z. B. SSH → Termius).
            if let result = ToolBox.taskResult, result.success, let app = ToolBox.lastActedApp {
                let task = text
                Task { await Lessons.rememberApp(app, for: task) }
            }
            lines.append(.init(role: .oskar, text: answer))
            if speak {
                if Self.cameraOpen {
                    // Kamera-Fernauslöser offen: nichts vorlesen (landete im Video und in der Befehlserkennung)
                    SpeechOutput.shared.stop()
                } else if streaming {
                    // Schon (teilweise) vorgelesen? Nur ergänzen, was die Nachbearbeitung geändert oder angehängt hat.
                    if !Self.covers(SpeechOutput.shared.streamedText, answer) {
                        SpeechOutput.shared.appendStream((SpeechOutput.shared.hasText ? " " : "") + answer)
                    }
                    await SpeechOutput.shared.finishStream()
                } else {
                    await SpeechOutput.shared.speak(answer)
                }
                // Wurde für das Vorlesen im Hintergrund wach gehalten → jetzt freigeben
                BackgroundSpeech.release()
            } else {
                SwarmSignal.shared.mode = .idle
                if let e = EmotionText(answer).last { SwarmSignal.shared.feel(e, hold: 8) }
                Certainty.showInChat(answer)
                SwarmBoard.shared.play(answer)
            }
            return answer
        } catch {
            // Angefangene Ausgabe beenden (beim Unterbrechen ist sie schon verklungen)
            if streaming, !interrupting { SpeechOutput.shared.stop() }
            if interrupting {
                // Vom Nutzer unterbrochen – kein „Abgebrochen.“, das Gespräch geht einfach weiter
            } else if error is CancellationError || (error as? URLError)?.code == .cancelled {
                lines.append(.init(role: .system, text: "Abgebrochen."))
                AgentJournal.answer("(vom Nutzer abgebrochen)")
            } else {
                lines.append(.init(role: .system, text: error.localizedDescription))
                SwarmSignal.shared.gesture(.failed)
            }
            SwarmSignal.shared.mode = .idle
            return nil
        }
    }

    /// Laufende Anfrage des Modells. Doppelklick auf OSKAR bricht sie ab.
    private var askTask: Task<String, Error>?
    /// Die laufende Anfrage kam per Stimme (Füllwörter, Gesprächsstil).
    private var voiceTurn = false
    /// Der Nutzer redet gerade dazwischen – laufende Antwort wird verworfen, ohne „Abgebrochen.“
    private var interrupting = false

    /// Deckt das schon Vorgelesene die endgültige Antwort ab (bis auf Kleinigkeiten)?
    static func covers(_ streamed: String, _ answer: String) -> Bool {
        func words(_ s: String) -> [String] {
            EmotionText(s).plain.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let a = words(answer)
        guard !a.isEmpty else { return true }
        let said = Set(words(streamed))
        return Double(a.filter(said.contains).count) / Double(a.count) >= 0.85
    }

    /// Direktbefehle für die Tafel im Schwarm – man sieht das Ergebnis, gesagt wird nichts.
    private func boardTurn(_ text: String) -> String? {
        let board = SwarmBoard.shared
        guard Prefs.swarmBoard, let cmd = BoardCommand.match(text, open: board.isOpen) else { return nil }
        switch cmd {
        case .close: board.close()
        case .wipe: board.write([BoardLine(kind: .wipe)])
        case .reopen: guard board.reopen() else { return nil }
        case .write(let what):
            guard !CreationStage.shared.isOpen else { return nil }
            board.write([BoardLine(kind: .text, body: what)])
        }
        return ""
    }

    /// Direktbefehle rund um OSKARs Werke. nil = keiner, weiter im normalen Ablauf.
    private func creationTurn(_ text: String, speak: Bool) async -> String? {
        let stage = CreationStage.shared, store = CreationStore.shared
        guard !isBusy, let cmd = CreationCommand.match(text, open: stage.phase == .shown, titles: store.all.map(\.title)) else { return nil }
        lastDirect = nil
        let input: JSON
        switch cmd {
        case .bigger, .smaller:
            stage.resize(cmd == .bigger ? stage.size.bigger : stage.size.smaller)
            return ""
        case .list: showCreations = true; return ""
        case .make(let wish): input = ["action": "make", "wish": .string(wish)]
        case .open(let name): input = ["action": "open", "name": .string(name)]
        case .start(let name): input = ["action": "start", "name": .string(name)]
        case .close: input = ["action": "close"]
        case .undo: input = ["action": "undo"]
        case .redo: input = ["action": "redo"]
        }
        guard case .make(let wish) = cmd else {
            var out = ToolOutput.text("")
            await ToolBox.report("creation", input) { out = await CreationTool.run(input); return out }
            // Nur der erste Satz ist für den Nutzer, danach folgt der Inhalt fürs Modell
            let reply = String((out.content.string ?? "").replacingOccurrences(of: "Fehler: ", with: "").prefix { $0 != "\n" })
            lines.append(.init(role: .oskar, text: reply))
            // Was man sieht, muss er nicht auch noch sagen – nur, wenn etwas nicht ging
            if speak, out.isError { await SpeechOutput.shared.speak(reply) }
            return reply
        }
        isBusy = true
        status = ""
        SwarmSignal.shared.mode = .thinking
        // Kurz zusagen, während er schon anfängt
        let promise = Task { if speak { await SpeechOutput.shared.speak(["Klar, ich bau dir das.", "Gern, schau zu.", "Mach ich, einen Moment."].randomElement()!); if isBusy { SwarmSignal.shared.mode = .thinking } } }
        let run = Task { @MainActor () throws -> String in
            var result = CreationStage.Outcome(text: "", ok: false)
            await ToolBox.report("creation", input) {
                result = await stage.build(wish)
                return result.ok ? .text(result.text) : .error(result.text)
            }
            return result.text
        }
        askTask = run
        lastTask = text
        AgentJournal.task(text)
        let raw = (try? await run.value) ?? "Abgebrochen."
        askTask = nil
        await promise.value
        isBusy = false
        SwarmSignal.shared.mode = .idle
        guard !run.isCancelled, raw != "Abgebrochen." else {
            lines.append(.init(role: .system, text: "Abgebrochen."))
            status = ""
            return nil
        }
        let reply = raw.replacingOccurrences(of: "Fehler: ", with: "")
        AgentJournal.answer(reply)
        // Das Gesprächsmodell war nicht dabei – es soll trotzdem wissen, was gebaut wurde
        agent.adopt(context: "[Du hast dem Nutzer eben ein Werk gebaut. Wunsch: \(wish.prefix(300)). Ergebnis: \(reply.prefix(300))]")
        lines.append(.init(role: raw.hasPrefix("Fehler") ? .system : .oskar, text: reply))
        if speak { await SpeechOutput.shared.speak(reply) }
        return reply
    }

    /// Denkprozess (und laufende Werkzeug-Schleife) abbrechen; spricht OSKAR gerade, verstummt er.
    func cancelThinking() {
        if let t = askTask, !t.isCancelled {
            t.cancel()
            status = "Breche ab …"
            SpotifyService.log("Vom Nutzer per Doppelklick abgebrochen")
        }
        if SpeechOutput.shared.isSpeaking { SpeechOutput.shared.stop() }
    }

    func submitTyped(_ text: String) {
        // Auch getippte Fragen werden vorgelesen – abschaltbar unter Einstellungen → Stimme.
        let speak = voiceMode || UserDefaults.standard.object(forKey: "speakTypedReplies") as? Bool ?? true
        Task { await send(text, speak: speak) }
    }

    /// Liste der Werke zeigen.
    var showCreations = false

    private(set) var isListening = false {
        didSet {
            #if os(macOS)
            // Musik leiser, solange OSKAR zuhört (wie beim Sprechen)
            guard isListening != oldValue else { return }
            isListening ? MusicDucker.shared.duck() : MusicDucker.shared.release()
            #endif
        }
    }
    /// Nur während des Zuhörens Zwischenergebnisse annehmen (späte Ergebnisse ließen den Text sonst stehen).
    private var hearing = false

    /// Erkannten Satz 3 s nach der Bearbeitung ausblenden – außer es wird schon wieder etwas anderes angezeigt.
    private func fadeOutHeard(_ heard: String) {
        Task {
            try? await Task.sleep(for: .seconds(3))
            if partial == heard && !hearing { partial = "" }
        }
    }

    /// Tippen irgendwo: zuhören starten – oder, falls OSKAR gerade zuhört, beenden und abschicken.
    /// Spricht OSKAR gerade, unterbricht das Tippen ihn und er hört zu.
    func tapToTalk() {
        Handoff.shared.userIsHere()
        #if os(macOS)
        if CallSession.shared.isActive { return } // Mikrofon gehört gerade dem Anruf
        #endif
        if isListening { SpeechInput.shared.stop(); silent.cancel(); return }
        if voiceMode {
            // Gesprächsmodus hört selbst wieder zu – Antippen unterbricht nur OSKAR
            if SpeechOutput.shared.isSpeaking { SpeechOutput.shared.stop() }
            return
        }
        // `remarking`: Ungefragtes wird schon gerechnet – sonst spräche er gleich ins offene Mikrofon
        if SpeechOutput.shared.isSpeaking || remarking {
            SpeechOutput.shared.stop()
            // kurz warten, bis die laufende Antwort-Runde abgeschlossen ist
            Task { try? await Task.sleep(for: .milliseconds(250)); self.listenOrRead() }
            return
        }
        listenOrRead()
    }

    /// Mikrofon – oder Lippenlesen, wenn „Lautlos sprechen“ an ist und Sätze angelernt sind.
    private func listenOrRead() {
        configureLipServer()
        silent.usesPhrases = Prefs.silentPhrases
        let phrasesReady = Prefs.silentPhrases && !silent.trainedPhrases.isEmpty
        let freeReady = silent.server != nil || (Prefs.freeReading == .english && englishLipModelBundled)
        if Prefs.silentSpeech && (phrasesReady || freeReady) { readLips() } else { listenOnce() }
    }

    /// Freies Lippenlesen aus den Einstellungen übernehmen (Dienst sofort, englisches Modell sobald geladen).
    func configureLipServer() {
        MouthAlignment.standard = Prefs.lipAlignment
        let mode = Prefs.freeReading
        let s = Prefs.lipServer.trimmingCharacters(in: .whitespaces)
        silent.server = mode == .german
            ? URL(string: s).flatMap { $0.scheme?.hasPrefix("http") == true ? LipReadingServer(url: $0) : nil } : nil
        let personal = Prefs.usePersonalLip ? loadedPersonalReader : nil
        silent.englishReader = mode == .english ? (personal ?? loadedEnglishReader) : nil
        // Das Netz macht auch angelernte (deutsche) Sätze trennscharf – unabhängig vom freien Lesen
        silent.encoder = Prefs.silentSpeech ? loadedEnglishReader : nil
    }

    /// Ist das englische Lippenlese-Modell in der App enthalten?
    var englishLipModelBundled: Bool { EnglishLipReader.isAvailable(in: .main) }
    @ObservationIgnored private var loadedEnglishReader: EnglishLipReader?
    @ObservationIgnored private var englishReaderLoad: Task<EnglishLipReader?, Never>?

    /// Richtet Lippenlesen ein und lädt das Lippenlese-Netz bei Bedarf (einmalig, ~1–3 s) –
    /// für freies Englisch und als Merkmalsgeber für angelernte Sätze.
    /// - Returns: ob freies Lippenlesen bereit ist.
    @discardableResult
    func prepareFreeReading() async -> Bool {
        configureLipServer()
        let personal = Prefs.freeReading == .english && Prefs.usePersonalLip && personalLipModelAvailable
        if personal, loadedPersonalReader == nil {
            _ = await loadPersonalLipReader()
            configureLipServer()
        }
        // Original: für angelernte Sätze (deren Beispiele stammen vom Original) und freies Lesen ohne eigenes Modell
        if (Prefs.freeReading == .english && !personal) || Prefs.silentSpeech, englishLipModelBundled, loadedEnglishReader == nil {
            _ = await loadEnglishLipReader(warmDecoder: Prefs.freeReading == .english && !personal)
            configureLipServer()
        }
        return silent.readsFreeText
    }

    // MARK: Persönliches Lippenlese-Modell (auf dem Mac an die eigenen Lippen angepasst)

    /// Ordner des aktiven persönlichen Modells.
    static var personalLipDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/PersonalLipModel/active", isDirectory: true)
    }
    var personalLipModelAvailable: Bool {
        FileManager.default.fileExists(atPath: Self.personalLipDir.appendingPathComponent("AVSREncoder.mlmodelc").path)
    }
    @ObservationIgnored private var loadedPersonalReader: EnglishLipReader?

    func loadPersonalLipReader() async -> EnglishLipReader? {
        if let r = loadedPersonalReader { return r }
        guard personalLipModelAvailable else { return nil }
        let dir = Self.personalLipDir
        loadedPersonalReader = await Task.detached(priority: .userInitiated) { EnglishLipReader(directory: dir) }.value
        if let r = loadedPersonalReader { Task.detached(priority: .utility) { r.warmUp(decoder: true) } }
        return loadedPersonalReader
    }

    /// Das Modell, mit dem frei gelesen wird: das persönliche, wenn vorhanden und eingeschaltet, sonst das Original.
    func loadFreeLipReader() async -> EnglishLipReader? {
        if Prefs.usePersonalLip, let r = await loadPersonalLipReader() { return r }
        return await loadEnglishLipReader()
    }

    /// Nach neuem Training oder Umschalten: persönliches Modell neu laden.
    func reloadPersonalLipModel() async {
        loadedPersonalReader = nil
        configureLipServer()
        if Prefs.usePersonalLip, Prefs.freeReading == .english { _ = await loadPersonalLipReader() }
        configureLipServer()
    }

    /// Lädt das englische Lippenlese-Netz (einmalig) – auch unabhängig von den Einstellungen, z. B. für die Messung.
    func loadEnglishLipReader(warmDecoder: Bool = true) async -> EnglishLipReader? {
        if let r = loadedEnglishReader { return r }
        guard englishLipModelBundled else { return nil }
        let task = englishReaderLoad ?? Task.detached(priority: .userInitiated) { EnglishLipReader(bundle: .main) }
        englishReaderLoad = task
        loadedEnglishReader = await task.value
        if loadedEnglishReader == nil { englishReaderLoad = nil }
        // GPU-Programme einmal vorab übersetzen – sonst dauert der erste echte Versuch ~20 s
        if let r = loadedEnglishReader {
            Task.detached(priority: .utility) { r.warmUp(decoder: warmDecoder) }
        }
        return loadedEnglishReader
    }

    /// Einmal von den Lippen lesen und den erkannten Satz wie gesprochen ausführen.
    func readLips() {
        guard !isBusy else { return }
        SpeechOutput.shared.stop()
        silent.strictness = Prefs.silentStrictness
        Task {
            isListening = true
            SwarmSignal.shared.mode = .listening
            status = "Lese von deinen Lippen …"
            // Mundbewegung lässt den Schwarm pulsieren
            let pulse = Task { @MainActor in
                while !Task.isCancelled {
                    SwarmSignal.shared.level = max(SwarmSignal.shared.level, silent.level)
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            defer { pulse.cancel(); isListening = false; status = "" }
            do {
                if (Prefs.freeReading == .english && silent.englishReader == nil) || (englishLipModelBundled && silent.encoder == nil) {
                    status = "Lade Lippenlese-Modell …"
                    await prepareFreeReading()
                    status = "Lese von deinen Lippen …"
                }
                if silent.englishReader != nil { status = "Lese von deinen Lippen … (Englisch)" }
                else if silent.server != nil { status = "Lese von deinen Lippen … (freier Text)" }
                let reading = try await silent.read()
                pulse.cancel()
                guard let text = reading.best, !text.isEmpty else {
                    SwarmSignal.shared.mode = .idle
                    lines.append(.init(role: .system, text: "Nicht erkannt – sprich den Satz noch einmal deutlich."))
                    return
                }
                // Knapp erkannt oder frei gelesen → lieber nachfragen als das Falsche tun. Antwort per Kopf, ohne Hände.
                if !reading.isCertain {
                    partial = text
                    status = "Meintest du „\(text)“? Nicken = ja · Kopfschütteln = nein"
                    let answer = await silent.listener.awaitNod(timeout: 6)
                    status = ""
                    partial = ""
                    guard answer == true else {
                        SwarmSignal.shared.mode = .idle
                        lines.append(.init(role: .system, text: answer == false ? "Verworfen – sprich den Satz noch einmal."
                                                                                : "Keine Bestätigung – „\(text)“ nicht ausgeführt."))
                        return
                    }
                }
                #if os(macOS)
                // Wer lautlos spricht, während man weg ist, muss sich vor der Kamera ausweisen
                guard await PresenceWatch.shared.admitVoice() else {
                    SwarmSignal.shared.mode = .idle
                    lines.append(.init(role: .system, text: "Nicht ausgeführt – niemand Vertrautes vor der Kamera."))
                    return
                }
                #endif
                isListening = false
                status = ""
                partial = text
                await send(text)
                fadeOutHeard(text)
            } catch {
                SwarmSignal.shared.mode = .idle
                if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
            }
        }
    }

    /// Einmal zuhören, dann antworten.
    func listenOnce(afterWakeWord: Bool = false) {
        guard !isBusy else { return }
        SpeechOutput.shared.stop()
        Task {
            do {
                SpeechInput.shared.onPartial = { [weak self] in if self?.hearing == true { self?.partial = $0 } }
                SpeechInput.shared.onLikelyComplete = { Speculation.prefetch($0) }
                SpeechInput.shared.onBackchannelMoment = nil
        SpeechInput.shared.onWordSearch = nil
                Fillers.prepare()
                isListening = true
                hearing = true
                defer { isListening = false; hearing = false }
                let heard = try await SpeechInput.shared.listen(language: listenLanguage, afterWakeWord: afterWakeWord)
                hearing = false
                // Nur bekannte Stimmen: sagen, warum nichts passiert – außer der Fernseher hat „Hey Oskar“ gerufen
                if heard.isEmpty, SpeechInput.shared.ignoredOthers {
                    partial = ""
                    if !afterWakeWord { lines.append(.init(role: .system, text: "Nicht beantwortet – das war keine bekannte Stimme.")) }
                    return
                }
                #if os(macOS)
                // Stimme erzeugt keine Eingabe – wer redet, während man weg ist, muss sich vor der Kamera ausweisen.
                // isListening bleibt bis dahin an, damit ein zweites Antippen keine parallele Runde startet.
                // Einen klingelnden Wecker darf jeder ausmachen, auch im Dunkeln vor der Kamera.
                if !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !MacAlarms.shared.wants(heard) {
                    guard await PresenceWatch.shared.admitVoice() else {
                        partial = ""
                        lines.append(.init(role: .system, text: "Nicht beantwortet – niemand Vertrautes vor der Kamera."))
                        return
                    }
                }
                #endif
                isListening = false
                // Erkannten Satz während der Bearbeitung zeigen, danach ausblenden
                partial = heard
                voiceTurn = true
                await send(heard)
                voiceTurn = false
                fadeOutHeard(heard)
            } catch {
                partial = ""
                if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
            }
        }
    }

    // MARK: Gesprächsmodus

    func toggleVoiceMode() {
        Handoff.shared.userIsHere()
        voiceMode ? stopConversation() : startConversation()
    }

    /// Gesprächsmodus: hören → antworten → wieder hören, ohne Antippen. Während OSKAR spricht, kann man
    /// dazwischenreden. Endet mit „Danke, das war's“ oder nach zweimal Stille.
    /// Im Gespräch zuhören in der Sprache, in der OSKAR zuletzt geantwortet hat – wechselt man die Sprache
    /// („let's speak English“), antwortet OSKAR in der neuen Sprache und hört danach auch so zu.
    var listenLanguage: String { SpeechOutput.lastReplyLanguage ?? Prefs.language }

    func startConversation() {
        guard !voiceMode else { return }
        QuietCompany.shared.end()
        #if os(macOS)
        // Gilt man als weg (oder ist nicht sicher erkannt), startet kein freihändiges Zuhören – sonst könnte jemand
        // anderes einfach mit OSKAR reden.
        if PresenceWatch.shared.blocksHandsFree {
            lines.append(.init(role: .system, text: "Gesprächsmodus nicht gestartet – niemand Vertrautes vor der Kamera."))
            return
        }
        #endif
        voiceMode = true
        SpeechOutput.lastReplyLanguage = nil
        SpeechOutput.shared.conversationAudio = true
        // Engine mit Echounterdrückung bleibt fürs ganze Gespräch an – sonst kostet jeder Neustart Zeit
        if AudioHub.shared.voiceProcessing { try? AudioHub.shared.use("conversation") }
        Fillers.prepare()
        voiceTask?.cancel()
        voiceTask = Task { await conversationLoop() }
    }

    func stopConversation() {
        guard voiceMode else { return }
        // Nach dem Gespräch spricht wieder OSKAR
        Personas.resetToDefault()
        voiceMode = false
        SpeechOutput.shared.conversationAudio = false
        AudioHub.shared.release("conversation")
        #if os(macOS)
        MouthWatch.shared.stop()
        #endif
        SpeechInput.shared.onBackchannelMoment = nil
        SpeechInput.shared.onWordSearch = nil
        voiceTask?.cancel()
        voiceTask = nil
        SpeechInput.shared.cancel()
        isListening = false
        hearing = false
    }

    private func conversationLoop() async {
        var silentRounds = 0
        var carried: String?
        let english = { (self.simulation?.language ?? Prefs.language).hasPrefix("en") }
        while voiceMode && !Task.isCancelled {
            // Warten, bis OSKAR frei ist (z. B. noch spricht oder denkt)
            // Kamera-Fernauslöser offen: der hört selbst zu – Gespräch pausiert, bis die Kamera zu ist
            while voiceMode && (isBusy || remarking || SpeechOutput.shared.isSpeaking || isListening || Self.cameraOpen) && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard voiceMode, !Task.isCancelled else { break }
            var heard = ""
            if let c = carried {
                heard = c; carried = nil
            } else {
                do {
                    SpeechInput.shared.onPartial = { [weak self] in if self?.hearing == true { self?.partial = $0 } }
                    SpeechInput.shared.onLikelyComplete = { Speculation.prefetch($0) }
                    // Erzählt der Nutzer länger, ab und zu ein leises „mhm“ – nur mit Echounterdrückung, sonst hört die
                    // Erkennung OSKARs eigenes „mhm“ mit
                    SpeechInput.shared.onBackchannelMoment = { [weak self] in
                        guard let self, self.voiceMode, self.simulation == nil, Prefs.backchannels, QuietCompany.shared.allows(.casual),
                              AudioHub.shared.voiceProcessing, let clip = Fillers.clip(.backchannel) else { return }
                        SpeechOutput.shared.playBackchannel(clip)
                    }
                    // Wort auf der Zunge: leise das gesuchte Wort anbieten (nur mit Echounterdrückung – sonst hört OSKAR sich selbst)
                    SpeechInput.shared.onWordSearch = { [weak self] said in
                        guard let self, self.voiceMode, self.simulation == nil, Prefs.wordFinder, QuietCompany.shared.allows(.casual), AudioHub.shared.voiceProcessing else { return }
                        Task { @MainActor in
                            guard let word = await Humanity.guessWord(said), self.isListening,
                                  let buf = await SpeechOutput.shared.synthesize(word + "?", emotion: .neugierig, language: self.listenLanguage)
                            else { return }
                            SpeechOutput.shared.playBackchannel(buf, volume: 0.6)
                        }
                    }
                    hearing = true; isListening = true
                    heard = try await SpeechInput.shared.listen(language: simulation?.language ?? listenLanguage, silence: 1.2,
                                                                takeoverAfter: simulation != nil ? 30 : 45)
                    hearing = false; isListening = false
                    // OSKAR hat nach langem Monolog das Wort ergriffen → die Rolle darf einhaken
                    if SpeechInput.shared.endedByTakeover, simulation != nil, !heard.isEmpty {
                        tookOver = true
                    }
                } catch {
                    hearing = false; isListening = false; partial = ""
                    if !(error is CancellationError) { lines.append(.init(role: .system, text: error.localizedDescription)) }
                    stopConversation()
                    break
                }
            }
            heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard voiceMode else { break }
            if heard.isEmpty {
                silentRounds += 1
                if silentRounds >= 2, simulation == nil {
                    stopConversation()
                    // Still dabei: das Zuhören endet ohne Worte
                    guard QuietCompany.shared.allows(.casual) else { break }
                    await SpeechOutput.shared.speak(english() ? "I'll be here if you need me." : "Ich bin da, wenn du mich brauchst.")
                    break
                }
                continue
            }
            silentRounds = 0
            #if os(macOS)
            // Wer spricht, während man als weg gilt, muss sich vor der Kamera ausweisen – sonst endet das Gespräch
            // (einen klingelnden Wecker darf jeder ausmachen)
            let forAlarm = MacAlarms.shared.wants(heard)
            if !forAlarm {
                guard await PresenceWatch.shared.admitVoice() else {
                    partial = ""
                    stopConversation()
                    break
                }
            }
            // Während der Prüfung beendet?
            guard voiceMode, !Task.isCancelled else { partial = ""; break }
            #else
            let forAlarm = false
            #endif
            partial = heard
            if simulation == nil, !forAlarm, Self.endsConversation(heard) {
                lines.append(.init(role: .user, text: heard))
                stopConversation()
                // Eine im Gespräch begonnene stille Gesellschaft endet mit – `handle` bekommt den Abschied hier nie zu sehen
                QuietCompany.shared.end()
                let bye = english() ? "Alright, talk soon." : "Alles klar, bis später."
                lines.append(.init(role: .oskar, text: bye))
                await SpeechOutput.shared.speak(bye)
                fadeOutHeard(heard)
                break
            }
            // Antworten – und währenddessen auf Dazwischenreden achten
            replyFinished = false
            interruptedAt = nil
            let watcher = Task { await self.watchBargeIn() }
            voiceTurn = true
            let previous = lines.last?.id
            await send(heard)
            voiceTurn = false
            interrupting = false
            replyFinished = true
            let interruption = await watcher.value
            fadeOutHeard(heard)
            if let interruption, !interruption.isEmpty {
                carried = interruption
                // Ehrliches Gedächtnis: Im Verlauf steht nur, was OSKAR wirklich gesagt hat
                // (nur lokale Sätze wie „Du warst gerade bei …“ kommen dort gar nicht hinein – es zählen die Zeilen dieser Runde,
                // ein Willkommen davor hat mit der unterbrochenen Antwort nichts zu tun)
                let turn = lines.suffix(from: lines.lastIndex { $0.id == previous }.map { $0 + 1 } ?? 0)
                if let said = interruptedAt, !turn.contains(where: { $0.role == .oskar && $0.localOnly }) {
                    agent.noteInterrupted(question: heard, spoken: said)
                    if !said.isEmpty, lines.last?.role != .oskar { lines.append(.init(role: .oskar, text: said + " …")) }
                }
            }
        }
    }

    /// Hört zu, solange OSKAR antwortet (auch über mehrere Sprechabschnitte, z. B. Füllwort + Antwort).
    /// Sagt der Nutzer etwas, das nicht OSKARs Echo und kein bloßes „mhm“ ist, verstummt OSKAR und das Gesagte wird die nächste Eingabe.
    private func watchBargeIn() async -> String? {
        while voiceMode && !Task.isCancelled {
            while !SpeechOutput.shared.isSpeaking {
                if replyFinished || !voiceMode || Task.isCancelled { return nil }
                // Rückfrage offen und OSKAR still: hier auf „ja / nein / anders …“ hören. Bewusst an dieser Stelle –
                // während einer Antwort verwaltet nur diese Schleife das Mikrofon, es gibt also nie zwei Zuhörer.
                if ConfirmGate.shared.wantsVoice, !Self.cameraOpen, simulation == nil {
                    isListening = true
                    await ConfirmGate.shared.listenForAnswer(language: listenLanguage)
                    isListening = false
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            if let heard = await listenDuringSpeech() { return heard }
            // Abschnitt zu Ende ohne Unterbrechung – auf den nächsten warten (oder Ende der Antwort)
            if replyFinished && !SpeechOutput.shared.isSpeaking { return nil }
        }
        return nil
    }

    private func listenDuringSpeech() async -> String? {
        var triggered = false
        var ducked = false
        var undoDuck: Task<Void, Never>?
        SpeechInput.shared.onBackchannelMoment = nil
        SpeechInput.shared.onWordSearch = nil
        SpeechInput.shared.onPartial = { [weak self] p in
            guard let self else { return }
            // Erste eigene Worte des Nutzers: sofort leiser werden – wie jemand, der merkt, dass der andere ansetzt
            if !triggered, !ducked, Self.novelWords(p, spoken: SpeechOutput.shared.spokenText) > 0 {
                ducked = true
                SpeechOutput.shared.duck(true)
                undoDuck = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1300))
                    guard !Task.isCancelled, !triggered else { return }
                    ducked = false
                    SpeechOutput.shared.duck(false)   // war nur „mhm“ oder Geräusch → normal weiter
                }
            }
            if !triggered, Self.isBargeIn(p, spoken: SpeechOutput.shared.spokenText) {
                triggered = true
                undoDuck?.cancel()
                // Merken, was wirklich zu hören war, dann kurz ausklingen statt mitten in der Silbe abzubrechen
                // (Ungefragtes wie das Willkommen ist keine Antwort – das gehört nicht in den Verlauf des Modells)
                self.interruptedAt = self.remarking ? nil : SpeechOutput.shared.spokenPrefix
                self.interrupting = true
                SpeechOutput.shared.fadeOut()
                // Schreibt das Modell noch? Dann verwerfen – der Nutzer will etwas anderes
                if let t = self.askTask, !t.isCancelled { t.cancel() }
                SwarmSignal.shared.mode = .listening
                self.hearing = true
            }
            if triggered { self.partial = Self.stripEcho(p, spoken: SpeechOutput.shared.spokenText) }
        }
        // Antwort zu Ende, ohne dass jemand dazwischengeredet hat → Mithören beenden
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if !triggered && !SpeechOutput.shared.isSpeaking {
                    try? await Task.sleep(for: .milliseconds(350))
                    if !triggered && !SpeechOutput.shared.isSpeaking { SpeechInput.shared.cancel(); return }
                }
            }
        }
        defer { monitor.cancel(); hearing = false }
        do {
            let heard = try await SpeechInput.shared.listen(language: simulation?.language ?? listenLanguage, silence: 1.3, bargeIn: true)
            return triggered ? Self.stripEcho(heard, spoken: SpeechOutput.shared.spokenText) : nil
        } catch {
            return nil
        }
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Was OSKAR bis zur Unterbrechung wirklich gesagt hat (nil = nicht unterbrochen).
    private var interruptedAt: String?

    /// Wie viele Wörter des Gehörten weder OSKARs Echo noch bloße Zustimmung sind.
    static func novelWords(_ partial: String, spoken: String) -> Int {
        let own = Set(words(spoken))
        let backchannel: Set<String> = ["ja", "jaja", "mhm", "hm", "hmm", "aha", "okay", "ok", "genau", "achso", "ah", "oh", "äh", "ähm",
                                        "yes", "yeah", "yep", "uh", "huh", "mm", "um"]
        return words(partial).filter { !own.contains($0) && !backchannel.contains($0) }.count
    }

    /// Ist das Gehörte der Nutzer – und nicht OSKARs eigene Stimme aus dem Lautsprecher?
    static func isBargeIn(_ partial: String, spoken: String) -> Bool {
        let heard = words(partial)
        guard !heard.isEmpty else { return false }
        let own = Set(words(spoken))
        // Zustimmungslaute („mhm“, „ja genau“) unterbrechen nicht – im echten Gespräch auch nicht
        let backchannel: Set<String> = ["ja", "jaja", "mhm", "hm", "hmm", "aha", "okay", "ok", "genau", "stimmt", "richtig", "klar", "achso", "ah", "oh", "äh", "ähm",
                                        "yes", "yeah", "yep", "right", "sure", "uh", "huh", "mm", "um"]
        let novel = heard.filter { !own.contains($0) && !backchannel.contains($0) }
        let stops: Set<String> = ["stopp", "stop", "warte", "halt", "moment", "wait", "hold", "nein", "no"]
        if let first = heard.first(where: { !own.contains($0) }), stops.contains(first) { return true }
        // Widerspruch darf sofort unterbrechen, sonst erst ab vier eigenen Wörtern (nicht beim bloßen Zustimmen)
        let objection: Set<String> = ["nicht", "falsch", "quatsch", "stimmt nicht", "doch", "aber", "wrong", "not", "actually"]
        if novel.count >= 2, novel.contains(where: objection.contains) { return true }
        return novel.count >= 4 && novel.count * 2 >= heard.count
    }

    /// Echo-Wörter am Anfang entfernen (das Mikrofon hat OSKAR selbst noch mitgehört).
    static func stripEcho(_ text: String, spoken: String) -> String {
        let own = Set(words(spoken))
        var parts = text.split(separator: " ").map(String.init)
        while let w = parts.first, own.contains(words(w).first ?? "") { parts.removeFirst() }
        return parts.joined(separator: " ")
    }

    static func startsConversation(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.range(of: #"\b(lass uns (reden|quatschen|plaudern|unterhalten)|gesprächsmodus|unterhalte dich mit mir|lass uns ein gespräch führen|conversation mode|let'?s (talk|chat))\b"#, options: .regularExpression) != nil
    }

    static func endsConversation(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if ["stopp", "stop", "ende", "tschüss", "tschüs", "bye", "goodbye"].contains(t) { return true }
        return t.range(of: #"(das war'?s|das wars|gespräch beenden|beende das gespräch|gesprächsmodus aus|danke,? oskar$|bis später$|that'?s all|end (the )?conversation)"#, options: .regularExpression) != nil
    }

    // MARK: Mitschauen

    /// Mitschauen starten; spricht die Begrüßung des Profils. `handsFree` startet den Gesprächsmodus dazu.
    func startCopilot(profile: CopilotProfile, goal: String, source: CopilotSourceChoice, handsFree: Bool, speak: Bool = true) async throws {
        try await CopilotSession.shared.start(profile: profile, goal: goal, source: source)
        QuietCompany.shared.end()
        lines.append(.init(role: .system, text: "Mitschauen: \(profile.title)\(goal.isEmpty ? "" : " – \(goal)") · \(source.label)"))
        if handsFree, !voiceMode { startConversation() }
        var hello = profile.greeting
        // Rezept-Link im Ziel → exakt übernehmen
        if let url = CopilotRecipe.link(in: goal) {
            status = "Lade Rezept …"
            do {
                let r = try await CopilotSession.shared.loadRecipe(url)
                hello = "Rezept übernommen: „\(r.title)“, \(r.ingredients.count) Zutaten, \(r.steps.count) Schritte – genau wie auf der Seite. Los geht's mit: \(r.steps.first ?? "")"
            } catch {
                hello = "\(error.localizedDescription) Ich schaue trotzdem mit."
            }
            status = ""
        }
        lines.append(.init(role: .oskar, text: hello))
        if speak { await SpeechOutput.shared.speak(hello) }
    }

    func stopCopilot() {
        let bye = CopilotSession.shared.stop()
        if !bye.isEmpty { lines.append(.init(role: .oskar, text: bye)) }
    }

    /// Frage zum Gesehenen beantworten (Knopf „Jetzt hinschauen“ oder gesprochene Frage).
    @discardableResult
    func copilotAsk(_ question: String, speak: Bool = true, echo: Bool = true) async -> String {
        if echo { lines.append(.init(role: .user, text: question)) }
        isBusy = true
        status = "Schaue hin …"
        SwarmSignal.shared.mode = .thinking
        let reply = await CopilotSession.shared.ask(question)
        isBusy = false; status = ""
        SwarmSignal.shared.mode = .idle
        lines.append(.init(role: .oskar, text: reply))
        if speak { await SpeechOutput.shared.speak(reply) }
        return reply
    }

    /// Von sich aus sprechen (Schritt fertig, Denkanstoß, Warnung): auf eine freie Gelegenheit warten, nicht ins Wort fallen.
    func copilotSay(_ text: String, urgent: Bool) async {
        guard QuietCompany.shared.allows(urgent ? .critical : .casual) else {
            lines.append(.init(role: .oskar, text: text))
            return
        }
        if !urgent {
            for _ in 0..<40 {
                if !isBusy, !remarking, !SpeechOutput.shared.isActive, partial.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            // Nach 20 s immer noch keine Lücke → der Moment ist vorbei
            if isBusy || remarking || SpeechOutput.shared.isActive { return }
        } else if SpeechOutput.shared.isActive {
            SpeechOutput.shared.stop()
        }
        lines.append(.init(role: .oskar, text: text))
        await SpeechOutput.shared.speak(text)
    }

    private func copilotCommand(_ text: String, speak: Bool) async -> String? {
        let session = CopilotSession.shared
        if session.active, CopilotSession.matchesStop(text) {
            let bye = session.stop()
            lines.append(.init(role: .oskar, text: bye))
            if speak { await SpeechOutput.shared.speak(bye) }
            return bye
        }
        // Angebotener Timer („Abkühlen: 20 Minuten. Soll ich dir einen Timer stellen?“) → „ja“ / „nein“
        if session.active, session.offeredTimer != nil {
            let t = text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted.union(.whitespaces))
            if t.range(of: #"^(ja|jo|jep|gerne?|bitte|ok(ay)?|klar|mach( das| mal)?|ja,? bitte|ja gerne|stell (ihn|den timer)|yes)\b"#, options: .regularExpression) != nil {
                return await copilotSetTimer(speak: speak)
            }
            if t.range(of: #"^(nein|nee|nö|nicht nötig|brauch ich nicht|no)\b"#, options: .regularExpression) != nil {
                _ = session.takeOfferedTimer()
                return await copilotReply("Okay, kein Timer.", speak)
            }
        }
        if session.active, let level = CopilotSession.matchChattiness(text, current: session.chattiness) {
            session.chattiness = level
            let reply: String
            switch level {
            case .onAsk: reply = "Okay, ich sag nur noch was, wenn du fragst – oder wenn's gefährlich wird."
            case .reserved: reply = "Okay, ich halte mich zurück und melde mich nur bei Fehlern."
            case .accompanying: reply = "Okay, ich sag bei fertigen Schritten kurz was."
            case .commentator: reply = "Alles klar, ich kommentiere jeden Schritt."
            }
            return await copilotReply(reply, speak)
        }
        guard let m = CopilotSession.matchStart(text) else { return nil }
        let source: CopilotSourceChoice
        #if os(macOS)
        if m.screen { source = .screen }
        else if let saved = CopilotSourceChoice.saved(for: m.profile.id) { source = saved }
        else if let cam = CopilotCamera.devices().first(where: CopilotCamera.isDeskView) ?? CopilotCamera.devices().first { source = .camera(id: cam.uniqueID) }
        else { source = .screen }
        #else
        guard let cam = CopilotSourceChoice.saved(for: m.profile.id) ?? CopilotCamera.devices().first.map({ .camera(id: $0.uniqueID) }) else {
            return await copilotReply(CopilotSourceError.noCamera.localizedDescription, speak)
        }
        source = cam
        #endif
        do {
            try await startCopilot(profile: m.profile, goal: m.goal, source: source, handsFree: false, speak: speak)
            return m.profile.greeting
        } catch {
            return await copilotReply(error.localizedDescription, speak)
        }
    }

    /// Den vom Mitschauen angebotenen Timer stellen.
    @discardableResult
    func copilotSetTimer(speak: Bool = true) async -> String {
        guard let offer = CopilotSession.shared.takeOfferedTimer() else { return "" }
        let req = AlarmControl.TimerRequest(minutes: offer.minutes)
        let result = await Self.direct("manage_alarms", ["action": "set", "time": .string("in \(offer.minutes) min")]) { await AlarmControl.runTimer(req) }
        return await copilotReply("\(offer.label): \(result)", speak)
    }

    private func copilotReply(_ reply: String, _ speak: Bool, spoken: String? = nil, localOnly: Bool = false) async -> String {
        lines.append(.init(role: .oskar, text: reply, localOnly: localOnly))
        if speak { await SpeechOutput.shared.speak(spoken ?? reply) }
        return reply
    }

    // MARK: Simulation

    func startSimulation(title: String, scenario: String, language: String, speak: Bool = true) async {
        do {
            let sim = try RolePlay(title: title, scenario: scenario, language: language)
            simulation = sim
            QuietCompany.shared.end()
            isBusy = true
            status = "Simulation wird vorbereitet …"
            defer { isBusy = false; status = "" }
            let english = language.hasPrefix("en")
            lines.append(.init(role: .system, text: english
                ? "Simulation: \(title). Say “hint” for a tip, “feedback” or “end simulation” to finish."
                : "Simulation: \(title). „Tipp“ gibt einen Hinweis, „Feedback“ oder „Simulation beenden“ beendet die Übung."))
            let opening = try await sim.open()
            lines.append(.init(role: .oskar, text: opening))
            if speak { await SpeechOutput.shared.speak(opening) }
            startConversation() // Üben geht am besten freihändig
        } catch {
            simulation = nil
            lines.append(.init(role: .system, text: "Simulation: \(error.localizedDescription)"))
        }
    }

    /// Simulation beenden – mit gesprochenem Feedback oder ohne.
    func endSimulation(feedback: Bool, speak: Bool = true) async {
        guard let sim = simulation else { return }
        simulation = nil
        guard feedback else {
            let t = sim.language.hasPrefix("en") ? "Simulation cancelled." : "Simulation abgebrochen."
            lines.append(.init(role: .system, text: t))
            return
        }
        isBusy = true
        status = "Werte das Gespräch aus …"
        defer { isBusy = false; status = "" }
        do {
            let fb = try await sim.feedback()
            lines.append(.init(role: .oskar, text: fb))
            if speak { await SpeechOutput.shared.speak(fb) }
        } catch {
            lines.append(.init(role: .system, text: "Feedback: \(error.localizedDescription)"))
        }
    }

    private func simulationTurn(_ sim: RolePlay, _ text: String, speak: Bool) async -> String? {
        let t = text.lowercased()
        if t.range(of: #"\b(abbrechen|cancel)\b"#, options: .regularExpression) != nil {
            await endSimulation(feedback: false, speak: speak)
            return nil
        }
        if t.range(of: #"(simulation beenden|beende die simulation|übung beenden|ende der übung|feedback|wie war ich|how did i do|end (the )?simulation)"#, options: .regularExpression) != nil
            || Self.endsConversation(text) {
            await endSimulation(feedback: true, speak: speak)
            return nil
        }
        isBusy = true
        status = "…"
        defer { isBusy = false; status = "" }
        SwarmSignal.shared.mode = .thinking
        do {
            let cutIn = tookOver
            tookOver = false
            let reply = try await sim.reply(to: text, cutIn: cutIn)
            lines.append(.init(role: .oskar, text: reply))
            if speak { await SpeechOutput.shared.speak(reply) } else { SwarmSignal.shared.mode = .idle }
            return reply
        } catch {
            SwarmSignal.shared.mode = .idle
            lines.append(.init(role: .system, text: error.localizedDescription))
            return nil
        }
    }

    /// Andere Persona übernimmt – ohne Ansage: Wolke, Titel, Stimme und Modell wechseln, sie antwortet als Nächstes.
    func switchPersona(to id: String) {
        let old = Personas.active.name
        Personas.activate(id)
        let p = Personas.active
        guard p.name != old else { return }
        personaName = p.name
        personaColor = p.color
        SwarmSignal.shared.color = p.color
        agent.personaSwitched(from: old, to: p.name)
    }

    /// Von einem anderen Gerät mitgebrachter Verlauf: nur Kontext fürs Modell, keine Anfrage – löst nichts aus.
    func adoptContext(_ note: String) { agent.adopt(context: note) }

    func newConversation() {
        Personas.resetToDefault()
        agent.reset()
        lines.removeAll()
    }

    // MARK: SafeWake

    func runSafeWake() {
        guard !isBusy else { return }
        Task {
            isBusy = true
            status = "Bereite dein Briefing vor …"
            defer { isBusy = false; status = "" }
            do {
                try await SafeWakeRunner.run()
            } catch {
                SwarmSignal.shared.mode = .idle
                lines.append(.init(role: .system, text: "Morning Briefing: \(error.localizedDescription)"))
            }
        }
    }

    #if os(macOS)
    /// Wecker mit Briefing gestoppt. Denkt OSKAR gerade noch an etwas anderem, kurz warten statt das Briefing auszulassen.
    /// Zugehört wird dabei nicht mehr, sonst hielte OSKAR sein eigenes Briefing für eine Frage.
    private func briefAfterAlarm() {
        // Sofort: Die Gesprächsschleife ginge sonst gleich in die nächste Runde.
        stopConversation()
        Task {
            for _ in 0..<240 where isBusy { try? await Task.sleep(for: .milliseconds(250)) }
            stopConversation()   // inzwischen neu begonnen
            if isListening { SpeechInput.shared.cancel() }
            runSafeWake()
        }
    }
    #endif

    /// App kommt nach vorn (z. B. nach dem Entsperren): Briefing anzeigen und ggf. den Song nachholen.
    func didBecomeActive() {
        AppIconSync.refresh()
        if let text = SafeWakeRunner.recentBriefingText(), !lines.contains(where: { EmotionText($0.text).plain == EmotionText(text).plain }) {
            lines.append(.init(role: .oskar, text: text))
        }
        SafeWakeRunner.playPendingSong()
        deliverNightReport()
    }

}
