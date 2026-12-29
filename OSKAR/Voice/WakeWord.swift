import AVFoundation
import Observation
#if os(iOS)
import UIKit
#endif

extension Prefs {
    /// Zuhören mit „Hey Oskar“ starten (Einstellungen → Zuhören per Sprache). Standard aus – das Mikrofon bleibt dafür offen.
    static var wakeWord: Bool {
        get { UserDefaults.standard.bool(forKey: "wakeWord") }
        set { UserDefaults.standard.set(newValue, forKey: "wakeWord") }
    }
}

/// „Hey Oskar“: wartet im Leerlauf auf die Anrede und startet dann das normale Zuhören.
///
/// Erkannt wird nur auf dem Gerät (SpeechAnalyzer). Gehörtes ohne Anrede wird laufend verworfen; behalten werden nur die
/// letzten Sekunden Ton im Arbeitsspeicher, damit „Hey Oskar, wie wird das Wetter?“ in einem Zug funktioniert:
/// `SpeechInput` bekommt sie beim Auslösen und schneidet die Anrede aus dem Text.
@MainActor
@Observable
final class WakeWord {
    static let shared = WakeWord()

    enum State: Equatable { case off, waiting, paused, problem(String) }
    private(set) var state = State.off

    static var supported: Bool {
        if #available(macOS 26.0, iOS 26.0, *) { return true }
        return false
    }

    @ObservationIgnored private var isAllowed: () -> Bool = { false }
    @ObservationIgnored private var onWake: () -> Void = {}
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let tape = Tape()
    /// Laufende Erkennung (AnalyzerSession – gespeicherte Properties dürfen keine @available-Typen haben).
    @ObservationIgnored private var session: AnyObject?
    @ObservationIgnored private var lastText = Date()
    @ObservationIgnored private var triggeredAt: Date?
    @ObservationIgnored private var retryAt = Date.distantPast
    /// Prüft gerade, ob eine bekannte Stimme gerufen hat.
    @ObservationIgnored private var checking = false
    /// Mikrofon wird anderswo gebraucht (Stimme anlernen).
    @ObservationIgnored var blocked = false

    private init() {}

    /// Einmal beim Start der App. `isAllowed`: Ist OSKAR gerade frei (hört, denkt und spricht nicht)?
    func start(isAllowed: @escaping () -> Bool, onWake: @escaping () -> Void) {
        self.isAllowed = isAllowed
        self.onWake = onWake
        refresh()
    }

    /// Nach dem Umschalten in den Einstellungen.
    func refresh() {
        watch?.cancel()
        watch = nil
        guard Prefs.wakeWord, Self.supported else { close(); state = .off; return }
        retryAt = .distantPast
        watch = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private var mayListen: Bool {
        #if os(iOS)
        guard UIApplication.shared.applicationState != .background else { return false }
        #endif
        return !blocked && isAllowed()
    }

    private func tick() async {
        if let t = triggeredAt {
            // Normalerweise holt SpeechInput den Ton sofort ab; kommt es nicht dazu, wieder von vorn
            if Date().timeIntervalSince(t) > 5 { close() }
            return
        }
        guard mayListen else {
            if engine != nil { close() }
            if case .problem = state {} else { state = .paused }
            return
        }
        // Mikrofon gewechselt oder von einer anderen App unterbrochen → neu öffnen
        if let engine, !engine.isRunning { close() }
        if engine == nil {
            guard Date() >= retryAt else { return }
            await open()
        } else if #available(macOS 26.0, iOS 26.0, *), let s = session as? AnalyzerSession, !s.text.isEmpty {
            let quiet = Date().timeIntervalSince(lastText)
            if quiet > Self.nameAloneAfter, Self.isNameAlone(s.text) {
                wakeUp()
            } else if quiet > 4 || s.text.count > 600 {
                // Gehörtes war nicht für OSKAR → verwerfen und frisch weiterhören
                await renewSession()
            }
        }
    }

    private func fail(_ message: String) {
        close()
        state = .problem(message)
        retryAt = Date().addingTimeInterval(5)
    }

    private func open() async {
        guard await SpeechInput.requestPermissions() else { return fail("Zugriff auf Mikrofon oder Spracherkennung fehlt.") }
        await renewSession()
        guard session != nil else { return fail("Sprachmodell noch nicht bereit – wird geladen oder fehlt für diese Sprache.") }
        // Während des Wartens kann sich alles geändert haben (angetippt, ausgeschaltet)
        guard Prefs.wakeWord, !Task.isCancelled, mayListen else { return close() }
        let engine = AVAudioEngine()
        do {
            #if os(iOS)
            // Im Hintergrund mitlaufen, ohne Musik leiser zu machen oder zu unterbrechen
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try audio.setActive(true)
            #endif
            let input = engine.inputNode
            #if os(macOS)
            MicChoice.apply(to: input.audioUnit)
            #endif
            let format = input.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return fail("Kein Mikrofon gefunden.") }
            let tape = tape
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in tape.append(buffer) }
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            return fail("Mikrofon ließ sich nicht starten.")
        }
        self.engine = engine
        state = .waiting
    }

    private func renewSession() async {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        guard let new = await AnalyzerSession.make(language: Prefs.language, fast: true) else { return }
        guard triggeredAt == nil else { return new.cancel() }   // inzwischen ausgelöst
        new.onText = { [weak self] text in self?.heard(text) }
        new.onError = { [weak self] _ in self?.fail("Spracherkennung unterbrochen.") }
        let old = session as? AnalyzerSession
        session = new
        lastText = Date()
        tape.feed { new.feeder.append($0) }
        old?.cancel()
        new.start()
    }

    private func heard(_ text: String) {
        lastText = Date()
        if Self.contains(text) { wakeUp() }
    }

    private func wakeUp() {
        guard triggeredAt == nil, !checking, engine != nil, mayListen else { return }
        // Nur bekannte Stimmen: erst prüfen, wer da ruft (einen klingelnden Wecker darf jeder ausmachen)
        guard KnownVoices.shared.mode == .only, !Self.alarmRings else { return trigger() }
        checking = true
        let heard = session
        Task {
            let admitted = await KnownVoices.shared.admitsCall(tape.buffers)
            checking = false
            guard session === heard, engine != nil, mayListen else { return }
            if admitted { trigger() } else { await renewSession() }
        }
    }

    private static var alarmRings: Bool {
        #if os(macOS)
        return MacAlarms.shared.isRinging
        #else
        return false
        #endif
    }

    private func trigger() {
        guard triggeredAt == nil else { return }
        triggeredAt = Date()
        tape.keepAll()
        onWake()
    }

    /// SpeechInput öffnet gleich das Mikrofon: Mithören beenden. Nach der Anrede gibt es den Ton der letzten Sekunden zurück.
    func handOver() -> [AVAudioPCMBuffer] {
        let early = triggeredAt == nil ? [] : tape.buffers
        close()
        return early
    }

    private func close() {
        let wasOpen = engine != nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        tape.clear()
        if #available(macOS 26.0, iOS 26.0, *) { (session as? AnalyzerSession)?.cancel() }
        session = nil
        triggeredAt = nil
        if state == .waiting { state = .paused }
        #if os(iOS)
        // Audio nur freigeben, wenn es sonst niemand braucht
        if wasOpen, isAllowed() || !Prefs.wakeWord, !SpeechOutput.shared.isSpeaking, !SpeechInput.shared.isHearing {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #else
        _ = wasOpen
        #endif
    }

    // MARK: Anrede im Text

    // Apples Erkennung macht aus „Hey Oskar“ gern „Herr Oskar“ oder nur „Oskar“ (mit synthetischen Stimmen geprüft) –
    // beides zählt, der bloße Name aber nur, wenn danach nichts kommt: „Oskar hat angerufen“ ist keine Anrede.
    private static let nameAloneAfter = 1.0
    private static let name = #"\bos[ck]+[ae]r?\b"#
    private static let call = #"\b(?:hey|hei|hej|hay|ey|he|her|herr|hi|hallo|okay|ok)\b[\s,.!–-]*"# + name

    private static func contains(_ text: String) -> Bool {
        text.range(of: call, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Nur der Name, höchstens mit einem kurzen (verhörten) Wort davor.
    private static func isNameAlone(_ text: String) -> Bool {
        text.range(of: "^\\W*(?:\\p{L}{1,4}\\W+)?" + name + "\\W*$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Was nach „Hey Oskar“ kommt – nil, solange die Anrede (noch) nicht im Text steht.
    static func command(in text: String) -> String? {
        guard let start = commandStart(in: text) else { return nil }
        let rest = text[start...]
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    /// Wo der Satz nach der Anrede beginnt.
    static func commandStart(in text: String) -> String.Index? {
        // Die genauere Erkennung verschluckt manchmal das „Hey“ – dann zählt der Name allein
        guard let r = text.range(of: call, options: [.regularExpression, .caseInsensitive])
                ?? text.range(of: name, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[r.upperBound...].firstIndex { $0.isLetter || $0.isNumber } ?? text.endIndex
    }

    /// Die letzten Sekunden Ton (nur im Arbeitsspeicher), vom Audio-Thread beschrieben.
    private final class Tape: @unchecked Sendable {
        private static let seconds = 4.0
        /// Nach dem Auslösen bis zur Übergabe nichts wegwerfen – aber auch nicht endlos sammeln.
        private static let secondsKept = 12.0
        private let lock = NSLock()
        private var kept: [AVAudioPCMBuffer] = []
        private var length = 0.0
        private var limit = seconds
        private var sink: ((AVAudioPCMBuffer) -> Void)?

        var buffers: [AVAudioPCMBuffer] { lock.withLock { kept } }
        func feed(_ sink: @escaping (AVAudioPCMBuffer) -> Void) { lock.withLock { self.sink = sink } }
        func keepAll() { lock.withLock { limit = Self.secondsKept } }
        func clear() { lock.withLock { kept = []; length = 0; limit = Self.seconds; sink = nil } }

        func append(_ buffer: AVAudioPCMBuffer) {
            // Der Puffer gehört der Engine und wird wiederverwendet → Kopie
            guard let copy = Self.copy(buffer) else { return }
            lock.lock(); defer { lock.unlock() }
            guard let sink else { return }
            kept.append(copy)
            length += Self.duration(copy)
            while length > limit, kept.count > 1 { length -= Self.duration(kept.removeFirst()) }
            sink(copy)
        }

        private static func duration(_ b: AVAudioPCMBuffer) -> Double { Double(b.frameLength) / b.format.sampleRate }

        private static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            guard b.frameLength > 0, let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
            out.frameLength = b.frameLength
            let from = UnsafeMutableAudioBufferListPointer(b.mutableAudioBufferList)
            let to = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
            for (s, d) in zip(from, to) {
                guard let sp = s.mData, let dp = d.mData else { return nil }
                memcpy(dp, sp, Int(min(s.mDataByteSize, d.mDataByteSize)))
            }
            return out
        }
    }

    #if DEBUG
    /// Diagnose ohne Mikrofon: „-oskarTestWake a.aiff,b.aiff“ – spielt Dateien in Echtzeit in die Erkennung.
    static func selfTest(_ paths: String) async {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        for path in paths.split(separator: ",").map(String.init) {
            let label = (path as NSString).lastPathComponent
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { print("[OSKAR.Wake] \(label): nicht lesbar"); continue }
            var made = await AnalyzerSession.make(language: Prefs.language, fast: true)
            for _ in 0..<10 where made == nil {   // Sprachmodell noch nicht bereit
                try? await Task.sleep(for: .seconds(1))
                made = await AnalyzerSession.make(language: Prefs.language, fast: true)
            }
            guard let quick = made else { print("[OSKAR.Wake] \(label): kein Sprachmodell"); continue }
            let tape = Tape()
            tape.feed { quick.feeder.append($0) }
            var woke: Double?
            let began = Date()
            var changed = Date()
            quick.onText = { t in
                changed = Date()
                if woke == nil, contains(t) { woke = Date().timeIntervalSince(began) - 1; tape.keepAll() }
            }
            quick.start()
            let step = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
            // 1 s Stille (das Mikrofon läuft ja schon), die Datei, 2,5 s Stille
            for i in -10 ..< 600 {
                guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) else { break }
                if i >= 0, file.framePosition < file.length { try? file.read(into: b, frameCount: step) }
                else if Double(i) / 10 > Double(file.length) / file.processingFormat.sampleRate + 2.5 { break }
                else { b.frameLength = step; memset(b.floatChannelData![0], 0, Int(step) * 4) }
                tape.append(b)
                if woke == nil, isNameAlone(quick.text), Date().timeIntervalSince(changed) > nameAloneAfter {
                    woke = Date().timeIntervalSince(began) - 1; tape.keepAll()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let quickText = await quick.finish()
            var then = "-"
            if woke != nil, let exact = await AnalyzerSession.make(language: Prefs.language) {
                for b in tape.buffers { exact.feeder.append(b) }
                exact.start()
                let t = await exact.finish()
                then = "„\(t)“ → Auftrag: \(command(in: t).map { "„\($0)“" } ?? "nil")"
            }
            print("[OSKAR.Wake] \(label): ausgelöst \(woke.map { String(format: "nach %.1f s", $0) } ?? "nein") | „\(quickText)“ | \(then)")
            fflush(stdout)
        }
        print("[OSKAR.Wake] fertig"); fflush(stdout)
    }
    #endif
}
