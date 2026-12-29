import AVFoundation
import Observation

extension Prefs {
    /// Redet eine bekannte Stimme, werden andere Stimmen aus dem Gehörten herausgefiltert. Wirkt nur mit angelernter Stimme.
    static var voiceFilter: Bool {
        get { UserDefaults.standard.object(forKey: "voiceFilter") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "voiceFilter") }
    }
    /// OSKAR nur von bekannten Stimmen steuern lassen. Standard aus.
    static var voiceOnly: Bool {
        get { UserDefaults.standard.bool(forKey: "voiceOnly") }
        set { UserDefaults.standard.set(newValue, forKey: "voiceOnly") }
    }
}

/// Eine angelernte Stimme. Gespeichert wird nur der Abdruck (Zahlen), keine Aufnahme.
struct KnownVoice: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Ein Abdruck je Anlernen – mehrere Räume oder Mikrofone machen die Erkennung sicherer.
    var prints: [[Float]]
    var model = SpeakerModel.id
    var added = Date()
}

/// Bekannte Stimmen: Ablage und Einstellung. Alles bleibt auf diesem Gerät und ist nicht Teil des Profil-Exports.
@MainActor
@Observable
final class KnownVoices {
    static let shared = KnownVoices()

    enum Mode { case off, filter, only }

    private(set) var voices: [KnownVoice] = []
    /// Ablage vorhanden, aber nicht lesbar – dann darf „nur bekannte Stimmen“ nicht still ausfallen.
    @ObservationIgnored private var unreadable = false
    /// Wann zuletzt eine bekannte Stimme sicher erkannt wurde (hilft bei einem kurzen „Ja“ gleich danach).
    @ObservationIgnored private var lastHeard = Date.distantPast

    private static let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("known-voices.data")
    }()

    private init() { read() }

    var mode: Mode {
        if unreadable { read() }
        guard !voices.isEmpty || unreadable else { return .off }
        return Prefs.voiceOnly ? .only : Prefs.voiceFilter && SpeakerModel.isAvailable && !unreadable ? .filter : .off
    }

    /// Begleitet einmal Zuhören, nil = alle Stimmen zählen.
    func gate() throws -> VoiceGate? {
        let mode = mode
        guard mode != .off else { return nil }
        let prints = usablePrints
        guard !prints.isEmpty, SpeakerModel.shared.load() else {
            guard mode == .only else { return nil }
            throw NSError(domain: "OSKAR", code: 12, userInfo: [NSLocalizedDescriptionKey:
                "OSKAR hört nur auf bekannte Stimmen, kann sie aber gerade nicht prüfen. In den Einstellungen unter „Bekannte Stimmen“ lässt sich das ausschalten oder neu anlernen."])
        }
        return VoiceGate(only: mode == .only, prints: prints, recently: Date().timeIntervalSince(lastHeard) < 20)
    }

    /// Beim Start der App: Modell schon laden, damit das erste Zuhören nicht wartet.
    func prepare() {
        guard mode != .off else { return }
        Task.detached(priority: .utility) { SpeakerModel.shared.load() }
    }

    func noteHeard() { lastHeard = Date() }

    /// Hat eine bekannte Stimme „Hey Oskar“ gesagt? Nur eine deutlich fremde wird abgewiesen – die Anrede ist kurz,
    /// und der Satz danach wird ohnehin noch einmal genau geprüft.
    func admitsCall(_ buffers: [AVAudioPCMBuffer]) async -> Bool {
        guard mode == .only else { return true }
        let prints = usablePrints
        let box = Buffers(list: buffers)
        return await Task.detached(priority: .userInitiated) {
            var converter: AVAudioConverter?
            let audio = box.list.reduce(into: [Float]()) { $0 += SpeakerTimeline.mono16k($1, &converter) ?? [] }
            let second = Int(SpeakerModel.rate)
            // Läuft nebenher der Fernseher, steckt die Anrede nur in einem der Abschnitte
            let parts = [audio.suffix(second * 5 / 2), audio.suffix(second * 3 / 2), audio.dropLast(second).suffix(second * 3 / 2)]
            let values = parts.compactMap { part -> Float? in
                let speech = SpeakerTimeline.speech(in: Array(part))
                return Self.similarity(speech, prints).map { $0 + SpeakerTimeline.shortBonus(speech.count) }
            }
            return (values.max() ?? 1) >= SpeakerTimeline.foreign
        }.value
    }

    private struct Buffers: @unchecked Sendable { let list: [AVAudioPCMBuffer] }

    private var usablePrints: [[Float]] { voices.filter { $0.model == SpeakerModel.id }.flatMap(\.prints) }

    /// Ähnlichkeit mit der ähnlichsten bekannten Stimme.
    nonisolated static func similarity(_ speech: [Float], _ prints: [[Float]]) -> Float? {
        guard let e = SpeakerModel.shared.embedding(speech) else { return nil }
        return prints.map { SpeakerModel.similarity(e, $0) }.max()
    }

    /// Wessen Stimme ist das? nil = keine bekannte.
    func name(of print: [Float]) -> String? {
        let best = voices.filter { $0.model == SpeakerModel.id }
            .map { v in (v.name, v.prints.map { SpeakerModel.similarity($0, print) }.max() ?? -1) }
            .max { $0.1 < $1.1 }
        return best.flatMap { $0.1 >= SpeakerTimeline.known ? $0.0 : nil }
    }

    // MARK: Ändern

    /// Neue Stimme, oder – mit `id` – ein weiterer Abdruck für eine vorhandene (höchstens fünf, der älteste fällt weg).
    func learn(_ print: [Float], name: String, id: UUID? = nil) throws {
        var all = voices
        if let i = all.firstIndex(where: { $0.id == id }) {
            all[i].prints = (all[i].model == SpeakerModel.id ? all[i].prints : []).suffix(4) + [print]
            all[i].model = SpeakerModel.id
        } else {
            all.append(KnownVoice(name: name, prints: [print]))
        }
        try save(all)
    }

    func rename(_ id: UUID, to name: String) throws {
        var all = voices
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].name = name
        try save(all)
    }

    func remove(_ id: UUID) throws {
        try save(voices.filter { $0.id != id })
        // Ohne bekannte Stimme könnte sonst niemand mehr mit OSKAR sprechen, sobald wieder eine dazukommt
        if voices.isEmpty { Prefs.voiceOnly = false }
    }

    private func save(_ all: [KnownVoice]) throws {
        try JSONEncoder().encode(all).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        voices = all
        unreadable = false
    }

    private func read() {
        guard FileManager.default.fileExists(atPath: Self.url.path) else { unreadable = false; return }
        guard let data = try? Data(contentsOf: Self.url), let all = try? JSONDecoder().decode([KnownVoice].self, from: data) else {
            unreadable = true
            return
        }
        voices = all
        unreadable = false
    }
}

/// Lässt beim Zuhören nur durch, was bekannte Stimmen gesagt haben. Gilt für ein Zuhören.
///
/// - Filtern: Sobald eine bekannte Stimme dabei ist, fallen die Wörter der anderen weg. Spricht nur jemand anderes, zählt es.
/// - Nur bekannte: Wörter anderer Stimmen zählen nie.
@MainActor
final class VoiceGate {
    let only: Bool
    let timeline: SpeakerTimeline
    /// Neue Bewertung – der Text kann sich geändert haben.
    var onChange: (() -> Void)?
    /// Was jeder sagen darf, z. B. „Stopp“ zum klingelnden Wecker.
    var free: (String) -> Bool = { _ in false }
    /// Zuletzt wurde etwas gehört, aber nichts davon gelten gelassen.
    private(set) var turnedAway = false
    private let recently: Bool

    init(only: Bool, prints: [[Float]], recently: Bool) {
        self.only = only
        self.recently = recently
        timeline = SpeakerTimeline { KnownVoices.similarity($0, prints) }
        timeline.onScore = { [weak self] in Task { @MainActor in self?.onChange?() } }
    }

    /// Der Text der bekannten Stimmen. `final`: Zuhören ist zu Ende, `timeline.finish()` ist gelaufen.
    func text(_ all: [SpeakerTimeline.Word], afterWakeWord: Bool, final: Bool) -> String {
        let words = afterWakeWord ? Self.afterCall(all) : all
        let raw = Self.join(words, keep: words.map { _ in true })
        turnedAway = false
        guard !raw.isEmpty, !free(raw) else { return raw }
        // Leerzeichen und Satzzeichen haben keine eigene Stimme – sie gehören zum Wort davor
        let spoken = words.indices.filter { words[$0].text.contains { $0.isLetter || $0.isNumber } }
        let verdicts = timeline.belongs(spoken.map { words[$0] }, unclear: !only || recently, final: final)
        // Die Anrede zählt hier mit: Wer „Hey Oskar“ gerufen hat, dem soll niemand den Satz wegnehmen
        let isKnown = all.contains { (timeline.similarity(at: $0.middle) ?? -1) >= SpeakerTimeline.known }
        if isKnown { KnownVoices.shared.noteHeard() }
        // Niemand Bekanntes dabei: beim bloßen Filtern gibt es nichts zu bevorzugen
        guard only || isKnown else { return raw }
        var keep = [Bool](repeating: false, count: words.count)
        for (n, i) in spoken.enumerated() { keep[i] = verdicts[n] ?? false }
        for i in words.indices where i > 0 && !spoken.contains(i) { keep[i] = keep[i - 1] }
        let out = Self.join(words, keep: keep)
        turnedAway = out.isEmpty
        return out
    }

    /// Ohne Zeiten je Wort (alte Spracherkennung vor macOS/iOS 26) zählt der ganze Satz oder gar nicht.
    func text(whole raw: String) -> String {
        guard !raw.isEmpty, !free(raw) else { turnedAway = false; return raw }
        let isKnown = timeline.best >= SpeakerTimeline.known
        if isKnown { KnownVoices.shared.noteHeard() }
        turnedAway = only && !isKnown && !(recently && timeline.best >= SpeakerTimeline.foreign)
        return turnedAway ? "" : raw
    }

    /// Alles nach „Hey Oskar“ – leer, solange die Anrede (noch) nicht im Text steht.
    private static func afterCall(_ words: [SpeakerTimeline.Word]) -> [SpeakerTimeline.Word] {
        let text = words.map(\.text).joined()
        guard let cut = WakeWord.commandStart(in: text) else { return [] }
        var skip = text.distance(from: text.startIndex, to: cut)
        var out: [SpeakerTimeline.Word] = []
        for w in words {
            if skip >= w.text.count { skip -= w.text.count; continue }
            var rest = w
            rest.text = String(w.text.dropFirst(skip))
            skip = 0
            out.append(rest)
        }
        if let first = out.first { out[0].text = first.text.prefix(1).uppercased() + first.text.dropFirst() }
        return out
    }

    private static func join(_ words: [SpeakerTimeline.Word], keep: [Bool]) -> String {
        var out = "", gap = false
        for (w, k) in zip(words, keep) {
            guard k else { gap = true; continue }
            // Wo etwas herausgefallen ist, dürfen die Nachbarn nicht zusammenkleben
            if gap, let a = out.last, let b = w.text.first, !a.isWhitespace, b.isLetter || b.isNumber { out += " " }
            gap = false
            out += w.text
        }
        return String(out.drop { !$0.isLetter && !$0.isNumber }).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#if DEBUG
extension VoiceGate {
    /// Diagnose ohne Mikrofon: „-oskarTestVoices bekannt.wav,gemisch1.wav,gemisch2.wav“ – lernt die erste Datei an (nur im
    /// Speicher) und spielt die übrigen in Echtzeit in Spracherkennung und Filter.
    static func selfTest(_ paths: String) async {
        guard #available(macOS 26.0, iOS 26.0, *) else { return }
        func open(_ path: String) -> AVAudioFile? { try? AVAudioFile(forReading: URL(fileURLWithPath: path)) }
        let files = paths.split(separator: ",").map(String.init)
        guard let first = files.first, let known = open(first),
              let all = AVAudioPCMBuffer(pcmFormat: known.processingFormat, frameCapacity: AVAudioFrameCount(known.length)),
              (try? known.read(into: all)) != nil else { print("[OSKAR.Stimmen] erste Datei nicht lesbar"); return }
        var converter: AVAudioConverter?
        guard let learned = VoiceEnrollment.print(of: SpeakerTimeline.mono16k(all, &converter) ?? []) else { print("[OSKAR.Stimmen] kein Modell"); return }
        print("[OSKAR.Stimmen] angelernt, durchgehend eine Person: \(learned.steady)")
        for path in files.dropFirst() {
            let label = (path as NSString).lastPathComponent
            let call = label.contains("hey")
            guard let file = open(path), let session = await AnalyzerSession.make(language: Prefs.language, timed: true) else {
                print("[OSKAR.Stimmen] \(label): nicht lesbar oder kein Sprachmodell"); continue
            }
            let gates = [VoiceGate(only: false, prints: [learned.print], recently: false), VoiceGate(only: true, prints: [learned.print], recently: false)]
            var partials: [String] = []
            let update = {
                let t = gates[1].text(session.words, afterWakeWord: call, final: false)
                if partials.last != t { partials.append(t) }
            }
            session.onText = { _ in update() }
            gates[1].onChange = update
            session.start()
            let step = AVAudioFrameCount(file.processingFormat.sampleRate / 20)
            while file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) {
                try? file.read(into: b, frameCount: step)
                session.feeder.append(b)
                for g in gates { g.timeline.append(b) }
                try? await Task.sleep(for: .milliseconds(48))
            }
            let raw = await session.finish()
            for g in gates { await g.timeline.finish() }
            gates[1].onChange = nil
            print("[OSKAR.Stimmen] \(label)\n   alles:   \(raw)\n   filtern: \(gates[0].text(session.words, afterWakeWord: call, final: true))"
                + "\n   nur:     \(gates[1].text(session.words, afterWakeWord: call, final: true)) (abgewiesen: \(gates[1].turnedAway), Zwischenstände \(partials.count), beste \(gates[1].timeline.best))")
            fflush(stdout)
        }
        print("[OSKAR.Stimmen] fertig"); fflush(stdout)
    }
}
#endif
