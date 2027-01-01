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

/// „Hey Oskar“ (oder „Hey“ und der Name einer anderen Persona): wartet im Leerlauf auf die Anrede und startet dann das
/// normale Zuhören. Wer gerufen wird, übernimmt.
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
    @ObservationIgnored private var onWake: (String) -> Void = { _ in }
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let tape = Tape()
    /// Laufende Erkennung, je Sprache eine (AnalyzerSession – gespeicherte Properties dürfen keine @available-Typen haben).
    /// Nur die eingestellte Sprache reicht nicht: Der englische Erkenner macht aus deutschen Sätzen samt Namen Unsinn.
    @ObservationIgnored private var sessions: [AnyObject] = []
    @ObservationIgnored private var lastText = Date()
    @ObservationIgnored private var triggeredAt: Date?
    /// Wen die letzte Anrede gemeint hat (Persona-ID).
    @ObservationIgnored private(set) var called = Persona.defaultID
    @ObservationIgnored private var retryAt = Date.distantPast
    /// Prüft gerade, ob eine bekannte Stimme gerufen hat.
    @ObservationIgnored private var checking = false
    /// Mikrofon wird anderswo gebraucht (Stimme anlernen).
    @ObservationIgnored var blocked = false

    private init() {}

    /// Einmal beim Start der App. `isAllowed`: Ist OSKAR gerade frei (hört, denkt und spricht nicht)?
    func start(isAllowed: @escaping () -> Bool, onWake: @escaping (_ persona: String) -> Void) {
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
        } else if #available(macOS 26.0, iOS 26.0, *), case let texts = (sessions as? [AnalyzerSession] ?? []).map(\.text), texts.contains(where: { !$0.isEmpty }) {
            let quiet = Date().timeIntervalSince(lastText)
            if quiet > Self.nameAloneAfter, let id = texts.lazy.compactMap({ Self.nameAlone($0) }).first {
                wakeUp(id)
            } else if quiet > 4 || texts.contains(where: { $0.count > 600 }) {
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
        guard !sessions.isEmpty else { return fail("Sprachmodell noch nicht bereit – wird geladen oder fehlt für diese Sprache.") }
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
        let new = await Self.makeSessions()
        guard !new.isEmpty else { return }
        guard triggeredAt == nil else { return new.forEach { $0.cancel() } }   // inzwischen ausgelöst
        for (i, s) in new.enumerated() {
            s.onText = { [weak self] text in self?.heard(text) }
            // Fällt die zweite Sprache aus, weiter mit der eingestellten
            if i == 0 { s.onError = { [weak self] _ in self?.fail("Spracherkennung unterbrochen.") } }
        }
        let old = sessions as? [AnalyzerSession] ?? []
        sessions = new
        lastText = Date()
        let feeders = new.map(\.feeder)
        tape.feed { b in feeders.forEach { $0.append(b) } }
        old.forEach { $0.cancel() }
        new.forEach { $0.start() }
    }

    /// Erkenner für die eingestellte und eine weitere Sprache, in der OSKAR zuhört.
    @available(macOS 26.0, iOS 26.0, *)
    private static func makeSessions() async -> [AnalyzerSession] {
        var out: [AnalyzerSession] = []
        for l in SpeechInput.listenLanguages(primary: Prefs.language).prefix(2) {
            if let s = await AnalyzerSession.make(language: l, fast: true) { out.append(s) }
        }
        return out
    }

    private func heard(_ text: String) {
        lastText = Date()
        if let c = Self.call(in: text) { wakeUp(c.persona) }
    }

    private func wakeUp(_ id: String) {
        guard triggeredAt == nil, !checking, engine != nil, mayListen else { return }
        // Nur bekannte Stimmen: erst prüfen, wer da ruft (einen klingelnden Wecker darf jeder ausmachen)
        guard KnownVoices.shared.mode == .only, !Self.alarmRings else { return trigger(id) }
        checking = true
        let heard = sessions.first
        Task {
            let admitted = await KnownVoices.shared.admitsCall(tape.buffers)
            checking = false
            guard sessions.first === heard, engine != nil, mayListen else { return }
            if admitted { trigger(id) } else { await renewSession() }
        }
    }

    private static var alarmRings: Bool {
        #if os(macOS)
        return MacAlarms.shared.isRinging
        #else
        return false
        #endif
    }

    private func trigger(_ id: String) {
        guard triggeredAt == nil else { return }
        called = id
        triggeredAt = Date()
        tape.keepAll()
        onWake(id)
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
        if #available(macOS 26.0, iOS 26.0, *) { (sessions as? [AnalyzerSession])?.forEach { $0.cancel() } }
        sessions = []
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
    private static let oskarCall = #"\b(?:hey|hei|hej|hay|ey|he|her|herr|hi|hallo|okay|ok)\b[\s,.!–-]*"# + name

    /// „Hey“ vor den übrigen Namen, samt Verhörern – ohne „Hallo“ und „Okay“: Personas können heißen wie echte Menschen.
    private static let hey = #"\b(?:hey|hei|hej|hay|ey|he|her|herr|hi)\b[\s,.!–-]*"#
    /// So wird „Hey“ auch noch verhört – zählt nur vor langen, unverwechselbaren Namen („Hello Altron“, aber nicht „Hallo Max“).
    private static let heyMisheard = #"\b(?:hel|hell|hello|hallo|hiya|tell you|tell your)\b[\s,.!–-]*"#

    /// Die erste Anrede im Text und wen sie meint.
    private static func call(in text: String) -> (range: Range<String.Index>, persona: String)? {
        var best = text.range(of: oskarCall, options: [.regularExpression, .caseInsensitive]).map { ($0, Persona.defaultID) }
        let others = Personas.custom
        for (greeting, personas) in [(hey, others), (heyMisheard, others.filter { Personas.soundKey($0.name).count >= 5 })] where !personas.isEmpty {
            var from = text.startIndex
            while let h = text.range(of: greeting, options: [.regularExpression, .caseInsensitive], range: from..<text.endIndex) {
                if let b = best, b.0.lowerBound <= h.lowerBound { break }
                if let (end, id) = spokenName(text[h.upperBound...], of: personas) { best = (h.lowerBound..<end, id); break }
                from = h.upperBound
            }
        }
        return best.map { (range: $0.0, persona: $0.1) }
    }

    /// Beginnt der Text mit dem Namen einer dieser Personas (auch ähnlich klingend)? Dann: wo er endet und wer es ist.
    private static func spokenName(_ text: Substring, of personas: [Persona]) -> (end: String.Index, id: String)? {
        for p in personas {
            let wanted = words(p.name[...]).map { $0.lowercased() }
            let said = words(text).prefix(wanted.count)
            guard !wanted.isEmpty, said.count == wanted.count, let end = said.last?.endIndex,
                  zip(said, wanted).allSatisfy({ $0.lowercased() == $1 })
                    || Personas.canonicalNames(in: said.joined(separator: " ")).lowercased() == p.name.lowercased() else { continue }
            return (end, p.id)
        }
        return nil
    }

    private static func words(_ text: Substring) -> [Substring] { text.split { !$0.isLetter && !$0.isNumber } }

    /// Nur ein Name, höchstens mit einem kurzen (verhörten) Wort davor – wen er meint.
    private static func nameAlone(_ text: String) -> String? {
        if text.range(of: "^\\W*(?:\\p{L}{1,4}\\W+)?" + name + "\\W*$", options: [.regularExpression, .caseInsensitive]) != nil {
            return Persona.defaultID
        }
        let all = words(text[...])
        guard let first = all.first else { return nil }
        for start in first.count <= 4 ? all.prefix(2) : all.prefix(1) {
            if let (end, id) = spokenName(text[start.startIndex...], of: Personas.custom),
               !text[end...].contains(where: { $0.isLetter || $0.isNumber }) { return id }
        }
        return nil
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
        guard let end = call(in: text)?.range.upperBound ?? nameEnd(in: text) ?? misheardEnd(in: text) else { return nil }
        return text[end...].firstIndex { $0.isLetter || $0.isNumber } ?? text.endIndex
    }

    private static func nameEnd(in text: String) -> String.Index? {
        if let r = text.range(of: name, options: [.regularExpression, .caseInsensitive]) { return r.upperBound }
        let called = Personas.custom.filter { $0.id == shared.called }
        return called.isEmpty ? nil : words(text[...]).lazy.compactMap { spokenName(text[$0.startIndex...], of: called)?.end }.first
    }

    /// Gerufen wurde schon – versteht die genauere Erkennung den Namen ganz anders („Hey Travis“, „Hi, Charlie“), ist es das
    /// Wort nach dem Gruß. Fehlt auch der Gruß, zählt ein ganzer Satz so, wie er ist: besser als die Frage zu verlieren.
    private static func misheardEnd(in text: String) -> String.Index? {
        let word = #"\b[\s,.!–-]*(?:[\p{L}\p{N}]+)?"#
        for p in [#"\b(?:hey|hei|hej|hay)"# + word, #"^\W*(?:hi|hel|hello|hallo|hiya)"# + word] {
            if let r = text.range(of: p, options: [.regularExpression, .caseInsensitive]) { return r.upperBound }
        }
        return words(text[...]).count >= 3 ? text.startIndex : nil
    }

    /// Die letzten Sekunden Ton (nur im Arbeitsspeicher), vom Audio-Thread beschrieben.
    private final class Tape: @unchecked Sendable {
        /// (ein schwer verständlicher Name steht manchmal erst nach 5 s im Text – die Anrede muss dann noch drauf sein)
        private static let seconds = 6.0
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
            var quick = await makeSessions()
            for _ in 0..<10 where quick.isEmpty {   // Sprachmodell noch nicht bereit
                try? await Task.sleep(for: .seconds(1))
                quick = await makeSessions()
            }
            guard !quick.isEmpty else { print("[OSKAR.Wake] \(label): kein Sprachmodell"); continue }
            let tape = Tape()
            let feeders = quick.map(\.feeder)
            tape.feed { b in feeders.forEach { $0.append(b) } }
            var woke: Double?, who = ""
            let began = Date()
            var changed = Date()
            for q in quick { q.onText = { t in
                changed = Date()
                if woke == nil, let c = call(in: t) { who = c.persona; shared.called = who; woke = Date().timeIntervalSince(began) - 1; tape.keepAll() }
            } }
            quick.forEach { $0.start() }
            let step = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
            // 1 s Stille (das Mikrofon läuft ja schon), die Datei, 2,5 s Stille
            for i in -10 ..< 600 {
                guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) else { break }
                if i >= 0, file.framePosition < file.length { try? file.read(into: b, frameCount: step) }
                else if Double(i) / 10 > Double(file.length) / file.processingFormat.sampleRate + 2.5 { break }
                else { b.frameLength = step; memset(b.floatChannelData![0], 0, Int(step) * 4) }
                tape.append(b)
                if woke == nil, let id = quick.lazy.compactMap({ nameAlone($0.text) }).first, Date().timeIntervalSince(changed) > nameAloneAfter {
                    who = id; shared.called = id
                    woke = Date().timeIntervalSince(began) - 1; tape.keepAll()
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            var quickText = ""
            for q in quick { quickText += (quickText.isEmpty ? "" : " / ") + (await q.finish()) }
            var then = "-"
            if woke != nil {
                then = ""
                for l in SpeechInput.listenLanguages(primary: Prefs.language) {
                    guard let exact = await AnalyzerSession.make(language: l) else { continue }
                    for b in tape.buffers { exact.feeder.append(b) }
                    exact.start()
                    let t = await exact.finish()
                    then += "\(l) \(String(format: "%.2f", exact.confidence ?? 0)) → \(command(in: t).map { "„\($0)“" } ?? "nil (\(t))")  "
                }
            }
            print("[OSKAR.Wake] \(label): ausgelöst \(woke.map { String(format: "nach %.1f s", $0) + " für " + (Personas.all.first { $0.id == who }?.name ?? "?") } ?? "nein") | „\(quickText)“ | \(then)")
            fflush(stdout)
        }
        print("[OSKAR.Wake] fertig"); fflush(stdout)
    }
    #endif
}
