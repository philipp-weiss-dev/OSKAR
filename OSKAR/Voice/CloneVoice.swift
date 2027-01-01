import AVFoundation
import Foundation

/// Eigene Stimmen: Referenzaufnahmen (10 s bis 5 min), aus denen der lokale Stimm-Server (Chatterbox über mlx-audio) klont.
/// Gespeichert unter Application Support/OSKAR/Voices – nichts verlässt den Mac.
struct CloneVoice: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// Wann bestätigt wurde, dass die Stimme verwendet werden darf (eigene Stimme oder Einverständnis).
    var consentAt: Date

    static let prefix = "clone:"
    var tag: String { Self.prefix + id }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("OSKAR/Voices", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    var file: URL { Self.folder.appendingPathComponent(id + ".wav") }
    private static var index: URL { folder.appendingPathComponent("voices.json") }

    static func all() -> [CloneVoice] {
        guard let data = try? Data(contentsOf: index), let list = try? JSONDecoder().decode([CloneVoice].self, from: data) else { return [] }
        return list.filter { FileManager.default.fileExists(atPath: $0.file.path) }
    }
    private static func save(_ list: [CloneVoice]) {
        try? JSONEncoder().encode(list).write(to: index, options: .atomic)
    }
    #if DEBUG
    /// Selbsttest: Stimme verwenden, ohne die gespeicherte Stimmwahl zu ändern.
    static var testOverride: CloneVoice?
    #endif

    static func voice(for tag: String) -> CloneVoice? {
        #if DEBUG
        if let v = testOverride { return v }
        #endif
        guard tag.hasPrefix(prefix) else { return nil }
        let id = String(tag.dropFirst(prefix.count))
        return all().first { $0.id == id }
    }

    /// Höchstens so viel Material wird gespeichert (mehr bringt bei Chatterbox kaum noch etwas).
    static let maxSeconds = 300

    /// Aufnahme oder Datei (WAV, M4A, MP3, AIFF …) übernehmen: Mono, 24 kHz, 16 Bit, höchstens 5 min, Stille vorn/hinten weg.
    /// `moods`: Stimmungs-Abschnitte der Aufnahme (Zeiten in der Rohaufnahme), z. B. aus dem mitlaufenden Beispieltext.
    static func add(name: String, from source: URL, moods: [MoodMark] = []) throws -> CloneVoice {
        let v = CloneVoice(id: UUID().uuidString, name: name.isEmpty ? "Eigene Stimme" : name, consentAt: Date())
        let cut = try normalize(source, to: v.file)
        v.saveMoods(MoodMark.shift(moods, by: -cut.trimmed, limit: cut.length))
        save(all() + [v])
        return v
    }

    /// Weiteres Material an eine Stimme anhängen (mehr Material = stabilerer, ähnlicherer Klang).
    static func append(_ v: CloneVoice, from source: URL, moods: [MoodMark] = []) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-voice-add.wav")
        let cut = try normalize(source, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let old = try AVAudioFile(forReading: v.file), add = try AVAudioFile(forReading: tmp)
        let fmt = old.processingFormat
        let gap = AVAudioFrameCount(fmt.sampleRate * 0.4)
        let total = min(AVAudioFrameCount(old.length + add.length) + gap, AVAudioFrameCount(Double(maxSeconds) * fmt.sampleRate))
        // Stimmungs-Abschnitte des neuen Stücks liegen hinter dem alten Material und der Pause
        let offset = (Double(old.length) + Double(gap)) / fmt.sampleRate - cut.trimmed
        let added = MoodMark.shift(moods, by: offset, limit: Double(total) / fmt.sampleRate)
        guard let a = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(old.length)),
              let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(add.length)),
              let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: total) else { throw AudioError(errorDescription: "Kein Speicher.") }
        try old.read(into: a); try add.read(into: b)
        let d = out.floatChannelData![0]
        var n = 0
        for i in 0..<Int(a.frameLength) where n < Int(total) { d[n] = a.floatChannelData![0][i]; n += 1 }
        for _ in 0..<Int(gap) where n < Int(total) { d[n] = 0; n += 1 }
        for i in 0..<Int(b.frameLength) where n < Int(total) { d[n] = b.floatChannelData![0][i]; n += 1 }
        out.frameLength = AVAudioFrameCount(n)
        let merged = v.file.deletingLastPathComponent().appendingPathComponent(v.id + "-merge.wav")
        let file = try AVAudioFile(forWriting: merged, settings: old.fileFormat.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: out)
        _ = try FileManager.default.replaceItemAt(v.file, withItemAt: merged)
        if !added.isEmpty { v.saveMoods(v.moods + added) }
    }

    // MARK: - Stimmungs-Abschnitte

    /// Ein Stück des Materials, das in einer bestimmten Stimmung gesprochen wurde (Sekunden im gespeicherten Material).
    struct MoodMark: Codable, Hashable {
        var start: Double
        var end: Double
        var emotion: String

        /// Zeiten verschieben (Zuschnitt, Anhängen) und auf das Material begrenzen; zu Kurzes fällt weg.
        static func shift(_ marks: [MoodMark], by delta: Double, limit: Double) -> [MoodMark] {
            marks.compactMap { m in
                let a = max(0, m.start + delta), b = min(limit, m.end + delta)
                return b - a >= 2 ? MoodMark(start: a, end: b, emotion: m.emotion) : nil
            }
        }
    }

    private var moodsFile: URL { Self.folder.appendingPathComponent(id + ".moods.json") }

    /// Gemerkte Stimmungs-Abschnitte dieser Stimme (leer bei Dateien oder frei Gesprochenem).
    var moods: [MoodMark] {
        guard let data = try? Data(contentsOf: moodsFile) else { return [] }
        return (try? JSONDecoder().decode([MoodMark].self, from: data)) ?? []
    }

    func saveMoods(_ marks: [MoodMark]) {
        if marks.isEmpty { try? FileManager.default.removeItem(at: moodsFile); return }
        try? JSONEncoder().encode(marks).write(to: moodsFile, options: .atomic)
    }

    /// Ähnliche Stimmungen, falls für die gewünschte nichts eingesprochen wurde.
    private static let moodNeighbors: [Emotion: [Emotion]] = [
        .freude: [.begeistert], .begeistert: [.freude, .ueberrascht], .ueberrascht: [.begeistert, .neugierig],
        .neugierig: [.ueberrascht], .ruhe: [.zuneigung], .zuneigung: [.ruhe], .besorgt: [.traurig], .traurig: [.besorgt],
    ]

    /// Abschnitte, aus denen der Stimm-Server die Vorlage für diese Emotion wählen soll – als [[Start, Ende]] in Sekunden.
    /// Die Grenzen sind geschätzt (Mitlauf nach Sprechtempo), daher an beiden Enden etwas eingerückt.
    /// Leer bei neutral oder ohne passendes Material – dann nimmt der Server das typischste Stück.
    func moodWindows(for emotion: Emotion?) -> [[Double]] {
        guard let emotion, emotion != .neutral else { return [] }
        let marks = moods
        for e in [emotion] + (Self.moodNeighbors[emotion] ?? []) {
            let w = marks.filter { $0.emotion == e.rawValue }.compactMap { m -> [Double]? in
                let a = m.start + 0.8, b = m.end - 0.8
                return b - a >= 3 ? [a, b] : nil
            }
            if !w.isEmpty { return w }
        }
        return []
    }

    /// Länge des gespeicherten Materials in Sekunden.
    var seconds: Double {
        guard let f = try? AVAudioFile(forReading: file) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    static func remove(_ v: CloneVoice) {
        try? FileManager.default.removeItem(at: v.file)
        v.saveMoods([])
        v.removeAllAccents()
        save(all().filter { $0.id != v.id })
    }

    struct AudioError: LocalizedError {
        let errorDescription: String?
    }

    /// Liefert, wie viel vorn abgeschnitten wurde und wie lang das Ergebnis ist (Sekunden) – für die Stimmungs-Abschnitte.
    @discardableResult
    static func normalize(_ source: URL, to target: URL) throws -> (trimmed: Double, length: Double) {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let input = try AVAudioFile(forReading: source)
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: input.processingFormat, to: mono) else {
            throw AudioError(errorDescription: "Dieses Audioformat kann ich nicht lesen.")
        }
        // Etwas mehr als das Maximum einlesen – Stille am Anfang wird gleich noch abgeschnitten
        let frames = AVAudioFrameCount(min(input.length, AVAudioFramePosition(input.processingFormat.sampleRate * Double(maxSeconds + 30))))
        guard let src = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: max(frames, 1)) else { throw AudioError(errorDescription: "Kein Speicher.") }
        try input.read(into: src, frameCount: frames)
        let outCap = AVAudioFrameCount(Double(frames) * 24_000 / input.processingFormat.sampleRate) + 4096
        guard let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: outCap) else { throw AudioError(errorDescription: "Kein Speicher.") }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true; status.pointee = .haveData; return src
        }
        if let err { throw err }
        // Stille an den Rändern abschneiden, auf maxSeconds begrenzen
        let n = Int(out.frameLength)
        let s = out.floatChannelData![0]
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(s[i])) }
        guard peak > 0.01 else { throw AudioError(errorDescription: "Die Aufnahme ist (fast) stumm.") }
        let gate = peak * 0.05
        var a = 0, b = n - 1
        while a < n, abs(s[a]) < gate { a += 1 }
        while b > a, abs(s[b]) < gate { b -= 1 }
        a = max(0, a - 2400); b = min(n - 1, b + 4800)
        let length = min(b - a + 1, maxSeconds * 24_000)
        guard length >= 3 * 24_000 else { throw AudioError(errorDescription: "Zu kurz – bitte mindestens 5, besser 10–30 Sekunden.") }
        let gain = min(0.9 / peak, 4)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        try? FileManager.default.removeItem(at: target)
        let file = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let clip = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(length)) else { throw AudioError(errorDescription: "Kein Speicher.") }
        clip.frameLength = AVAudioFrameCount(length)
        for i in 0..<length { clip.floatChannelData![0][i] = s[a + i] * gain }
        try file.write(from: clip)
        return (Double(a) / 24_000, Double(length) / 24_000)
    }

    /// Ein Absatz des Beispieltexts mit der Stimmung, in der er gesprochen werden soll.
    struct ReadingPart: Identifiable {
        let id = UUID()
        /// Anzeigename der Stimmung („traurig“, „sachlich“ …).
        let mood: String
        /// Passende OSKAR-Emotion (für eine spätere Auswahl stimmungsgleicher Vorlagen), nil = keine Entsprechung.
        let emotion: Emotion?
        /// Kurze Sprechanweisung.
        let hint: String
        let text: String
        var sentences: [String] { CloneVoice.sentences(text) }
    }

    /// Beispieltext zum Vorlesen (etwa 5 Minuten), Absatz für Absatz mit gezielter Stimmung: neutral, überrascht, ruhig,
    /// begeistert, neugierig, fröhlich, besorgt, traurig, genervt, herzlich – mit Fragen, Ausrufen und Zahlen.
    /// Gefühle hörbar (ruhig etwas übertrieben) einsprechen, dann klingt die geklonte Stimme lebendiger.
    /// Nur ein Vorschlag: Chatterbox klont allein aus dem Klang, der Text selbst wird nie ausgewertet.
    static let readingParts: [ReadingPart] = [
        .init(mood: "neutral", emotion: .neutral, hint: "ganz normal, wie im Gespräch",
              text: "Hallo, ich bin's. Heute probiere ich aus, wie meine Stimme klingt, wenn OSKAR mit ihr spricht. Ich lese einfach in Ruhe vor, so wie ich auch sonst rede. Wenn ich mich verspreche, ist das nicht schlimm – ich mache einfach weiter."),
        .init(mood: "neutral", emotion: .neutral, hint: "alltäglich, locker",
              text: "Der Morgen fängt bei mir meistens mit einem Kaffee an. Erst wenn die Tasse halb leer ist, schaue ich aufs Handy. Drei neue Nachrichten, ein verpasster Anruf und eine Erinnerung: Um halb zehn ist die Besprechung. Na gut, dann wird's heute wohl ein langer Tag."),
        .init(mood: "überrascht", emotion: .ueberrascht, hint: "ungläubig, Stimme geht hoch",
              text: "Weißt du eigentlich, wie spät es ist? Schon kurz nach elf? Das kann doch nicht sein! Wo ist denn die Zeit geblieben? Und was liegt denn da? Mein Schlüssel! Den suche ich seit Tagen!"),
        .init(mood: "ruhig", emotion: .ruhe, hint: "langsam, entspannt, mit Pausen",
              text: "Zum Mittagessen koche ich uns etwas Schönes. Erst die Zwiebeln fein schneiden, dann langsam in etwas Öl anbraten, bis sie goldbraun sind. Danach kommen zwei Knoblauchzehen dazu, eine Dose Tomaten und ein Schluck Wasser. Das Ganze lasse ich etwa zwanzig Minuten köcheln. Zum Schluss noch eine Prise Salz, etwas Pfeffer und frisches Basilikum. Ganz ruhig, wir haben Zeit."),
        .init(mood: "begeistert", emotion: .begeistert, hint: "aufgeregt, schneller, strahlend",
              text: "Und jetzt stell dir vor: Gestern hat mich eine alte Freundin angerufen, die ich seit fast zehn Jahren nicht gesehen habe! Ich habe sie sofort an der Stimme erkannt. Wir haben über eine Stunde geredet und so viel gelacht wie lange nicht mehr. Nächsten Monat kommt sie zu Besuch – ich freue mich riesig!"),
        .init(mood: "neugierig", emotion: .neugierig, hint: "interessiert, fragend",
              text: "Sag mal, wie funktioniert das eigentlich genau? Woher weiß der Computer, wie meine Stimme klingt? Reichen dafür wirklich ein paar Minuten? Und was passiert, wenn ich erkältet bin – erkennt er mich dann trotzdem? Das würde ich zu gern verstehen."),
        .init(mood: "sachlich", emotion: .neutral, hint: "klar und deutlich, wie eine Durchsage",
              text: "Ein paar Zahlen zum Üben: Der Zug fährt um vierzehn Uhr zweiunddreißig von Gleis sieben. Die Fahrt dauert ungefähr zwei Stunden und fünfzehn Minuten. Das Ticket hat neunundzwanzig Euro neunzig gekostet. Mein Geburtstag ist am dritten März, und dieses Jahr feiere ich mit Freunden am See."),
        .init(mood: "fröhlich", emotion: .freude, hint: "lächelnd sprechen",
              text: "Draußen hat es gerade aufgehört zu regnen, und jetzt kommt sogar die Sonne raus! Die Straßen glänzen, und es riecht nach nasser Erde. Wie schön! Gleich gehe ich eine Runde spazieren, am Fluss entlang bis zur alten Brücke und dann durch den Park zurück."),
        .init(mood: "besorgt", emotion: .besorgt, hint: "angespannt, leiser, zögernd",
              text: "Hoffentlich ist mit Oma alles in Ordnung. Sie hat seit gestern nicht zurückgerufen, und das ist eigentlich gar nicht ihre Art. Ich versuche es gleich noch einmal. Wenn sie wieder nicht rangeht, fahre ich lieber kurz vorbei. Sicher ist sicher."),
        .init(mood: "traurig", emotion: .traurig, hint: "leise, langsam, schwer",
              text: "Letzte Woche mussten wir uns von unserem alten Kater verabschieden. Er war fast achtzehn Jahre bei uns. Es ist seltsam still in der Wohnung, wenn morgens niemand mehr um die Beine streicht. Ich vermisse ihn sehr."),
        .init(mood: "genervt", emotion: nil, hint: "gereizt, mit Nachdruck",
              text: "Was mich allerdings wirklich nervt: Schon wieder hat jemand das leere Milchpaket zurück in den Kühlschrank gestellt. Wer macht denn so etwas? Ehrlich, das ist jetzt das dritte Mal diese Woche! Na ja, ich schreibe es eben auf die Einkaufsliste."),
        .init(mood: "herzlich", emotion: .zuneigung, hint: "warm, weich, nah",
              text: "Abends, wenn es still wird, mag ich es am liebsten. Dann mache ich das Licht ein bisschen dunkler, lege eine Decke über die Beine und lese noch ein paar Seiten. Und wenn du dann neben mir sitzt, ist der Tag einfach schön. Danke, dass du da bist."),
        .init(mood: "sachlich", emotion: .neutral, hint: "klar, aufzählend",
              text: "Kurz noch zur Erinnerung für morgen: Zuerst den Müll rausbringen, dann die Pflanzen gießen, und bitte nicht vergessen, die Waschmaschine anzuschalten. Um fünfzehn Uhr kommt der Handwerker wegen der Heizung. Falls ich nicht da bin, liegt der Ersatzschlüssel bei den Nachbarn im zweiten Stock."),
        .init(mood: "erzählend", emotion: .ruhe, hint: "wie beim Vorlesen einer Geschichte",
              text: "Als ich klein war, haben wir jeden Sommer bei meinen Großeltern auf dem Land verbracht. Es gab einen großen Garten mit Apfelbäumen, ein paar Hühner und einen alten Hund, der immer unter dem Küchentisch geschlafen hat. Morgens sind wir barfuß über die Wiese gelaufen, und abends hat meine Oma Geschichten erzählt, bis uns die Augen zugefallen sind. An diese Zeit denke ich heute noch gern zurück."),
        .init(mood: "fröhlich", emotion: .freude, hint: "gut gelaunt, einladend",
              text: "Hättest du Lust, am Wochenende etwas zu unternehmen? Wir könnten wandern gehen, ins Kino oder einfach gemütlich frühstücken. Oder lieber alles auf einmal? Sag einfach Bescheid, ich bin für fast alles zu haben!"),
        .init(mood: "verträumt", emotion: .ruhe, hint: "leise, gedehnt",
              text: "Neulich war ich auf einem kleinen Konzert in einer Bar um die Ecke. Die Band hat ruhige, fast verträumte Lieder gespielt, und irgendwann hat der ganze Raum leise mitgesungen. Niemand hat aufs Handy geschaut, alle waren einfach da. Solche Abende sind selten geworden."),
        .init(mood: "herzlich", emotion: .zuneigung, hint: "warm zum Abschied",
              text: "So, das war's für heute. Danke fürs Zuhören! Ich bin gespannt, wie meine Stimme gleich klingt. Bis bald, und mach's gut."),
    ]

    /// Text in Sätze zerlegen (nach . ! ? mit folgendem Leerzeichen).
    static func sentences(_ text: String) -> [String] {
        var out: [String] = [], current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            current.append(c)
            if ".!?".contains(c), i + 1 < chars.count, chars[i + 1] == " " {
                out.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { out.append(rest) }
        return out
    }
}

#if os(macOS)
/// Startet den lokalen Stimm-Server (Python aus ~/OSKARVoice/.venv) und erzeugt damit Sätze in der geklonten Stimme.
/// Der Server stirbt mit OSKAR (EOF auf stdin) und lauscht nur auf 127.0.0.1 mit Zufalls-Token.
@MainActor
@Observable
final class CloneVoiceServer {
    static let shared = CloneVoiceServer()

    enum Phase: Equatable { case stopped, starting, ready, failed(String) }
    private(set) var phase: Phase = .stopped
    private(set) var lastMs: Int?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var lifeline: FileHandle?
    @ObservationIgnored private var port: Int?
    @ObservationIgnored private var pending = ""
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let token = UUID().uuidString
    /// Gelernte Geschwindigkeit: Rechenzeit ≈ Faktor × (0,8 s + 0,0415 s je Zeichen), Audio ≈ Sekunden je Zeichen.
    /// (Gemessen mit 33 bis 225 Zeichen – eine zu flache Gerade unterschätzt lange Stücke, und mitten in der Antwort wird es still.)
    @ObservationIgnored private var speedFactor = switch Prefs.cloneVoiceSteps { case ...4: 0.4; case 5...7: 0.5; default: 0.8 }
    @ObservationIgnored private(set) var secondsPerChar = 0.058

    /// Ist die eigene Stimme gerade aktiv (gewählt und Server bereit)? Dann plant SpeechOutput lückenlos voraus.
    var isActive: Bool { phase == .ready && CloneVoice.voice(for: Personas.activeVoiceID) != nil }

    /// Geschätzte Rechenzeit für so viele Zeichen.
    func estimateSeconds(chars: Int) -> Double { speedFactor * Self.work(chars) }
    private static func work(_ chars: Int) -> Double { 0.8 + 0.0415 * Double(chars) }
    /// So viele Zeichen werden in dieser Zeit fertig.
    func chars(in seconds: Double) -> Int { max(0, Int((seconds / speedFactor - 0.8) / 0.0415)) }

    /// Nach einem Wechsel der Klang-Feinheit neu einschätzen (weniger Schritte = schneller).
    func qualityChanged() {
        speedFactor = switch Prefs.cloneVoiceSteps { case ...4: 0.4; case 5...7: 0.5; default: 0.8 }
    }

    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("OSKARVoice") }
    static var python: URL { folder.appendingPathComponent(".venv/bin/python") }
    /// Chatterbox V3, vorbereitet von Tools/voice/prepare-v3.py. Fehlt es, läuft das ältere Modell aus dem Hugging-Face-Cache.
    static var modelV3: URL { folder.appendingPathComponent("models/chatterbox-v3") }
    static var hasV3: Bool { FileManager.default.fileExists(atPath: modelV3.appendingPathComponent("model.safetensors").path) }
    /// mlx-audio ist installiert (Tools/voice/setup.sh).
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: python.path) }

    var phaseText: String {
        switch phase {
        case .stopped: "Aus"
        case .starting: "Startet …"
        case .ready: "Bereit" + (lastMs.map { " – letzter Satz in \(String(format: "%.1f", Double($0) / 1000)) s" } ?? "")
        case .failed(let m): "Fehler: \(m)"
        }
    }

    /// Nutzt irgendeine Persona eine eigene Stimme? Dann bleibt der Server an – ein Wechsel der Persona muss nicht neu laden.
    static var neededByAnyPersona: Bool { Personas.all.contains { CloneVoice.voice(for: $0.effectiveVoiceID) != nil } }

    /// Server starten, falls eine Persona eine eigene Stimme hat (beim App-Start und bei der Stimmwahl).
    func prepareIfSelected() {
        if Self.neededByAnyPersona { start() } else { stop() }
    }

    func start() {
        guard Self.isInstalled, process == nil else { return }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("oskar_voice_server.py")
        try? Self.script.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = Self.python
        p.arguments = ["-u", script.path]
        var env = ProcessInfo.processInfo.environment
        env["OSKAR_VOICE_TOKEN"] = token
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        if let v = CloneVoice.voice(for: Personas.activeVoiceID) { env["OSKAR_VOICE_WARM"] = v.file.path }
        if Self.hasV3 { env["OSKAR_VOICE_MODEL"] = Self.modelV3.path }
        // Modell und Tokenizer liegen auf dem Mac – kein Netz nötig
        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
        func cached(_ repo: String) -> Bool { FileManager.default.fileExists(atPath: cache.appendingPathComponent("models--mlx-community--\(repo)").path) }
        if cached("S3TokenizerV2"), Self.hasV3 || cached("chatterbox-8bit") { env["HF_HUB_OFFLINE"] = "1" }
        p.environment = env
        let stdin = Pipe()
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        p.standardInput = stdin
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ingest(data, from: p) } }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(proc) } }
        }
        do { try p.run() } catch {
            phase = .failed(error.localizedDescription); return
        }
        process = p
        lifeline = stdin.fileHandleForWriting
        phase = .starting
        SpotifyService.log("Stimm-Server: startet (\(Self.python.path))")
    }

    func stop() {
        guard let p = process else { return }
        process = nil; port = nil
        try? lifeline?.close(); lifeline = nil
        p.terminate()
        phase = .stopped
        resolve()
    }

    private func ingest(_ data: Data, from p: Process) {
        guard p === process else { return }
        pending += String(decoding: data, as: UTF8.self)
        while let cut = pending.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(pending[..<cut]).trimmingCharacters(in: .whitespaces)
            pending = String(pending[pending.index(after: cut)...])
            guard !line.isEmpty, !line.contains("%|") else { continue }
            SpotifyService.log("Stimm-Server: \(line)")
            if let r = line.range(of: #"ready on port (\d+)"#, options: .regularExpression) {
                port = Int(line[r].filter(\.isNumber))
                phase = .ready
                resolve()
                lastUse = Date()
                // Feste Sätze („Läuft.“ …) im Hintergrund fertig machen – danach kommen sie ohne Wartezeit
                if Prefs.language.hasPrefix("de") { prefillPhrases(AppModel.allConfirmations) }
            }
        }
    }

    private func exited(_ proc: Process) {
        guard proc === process else { return }
        process = nil; port = nil
        try? lifeline?.close(); lifeline = nil
        phase = .failed("Server beendet (Code \(proc.terminationStatus))")
        resolve()
    }

    private func resolve() {
        let w = waiters; waiters = []
        w.forEach { $0.resume() }
    }

    // MARK: Vorwärmen

    /// Letzte Anfrage an den Server. Länger ungenutzt lagert macOS das Modell aus (gemessen: erster Satz 10 s statt 2 s).
    @ObservationIgnored private var lastUse = Date.distantPast
    @ObservationIgnored private var warming: Task<Void, Never>?

    /// Modell zurück in den Arbeitsspeicher holen, während der Nutzer noch spricht oder tippt – dann ist die Antwort
    /// nicht ausgebremst. Ein winziger Satz („Hm.“) berührt alle Gewichte und die Stimm-Vorlage; das Ergebnis wird verworfen.
    func warmIfIdle() {
        guard phase == .ready, warming == nil, Date().timeIntervalSince(lastUse) > 40,
              let v = CloneVoice.voice(for: Personas.activeVoiceID) else { return }
        lastUse = Date()
        warming = Task { [weak self] in
            let t0 = Date()
            _ = await self?.request("Hm.", voice: v, emotion: nil, language: Prefs.language)
            #if DEBUG
            print("[OSKAR.Voice] vorgewärmt in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s")
            #endif
            self?.warming = nil
        }
    }

    // MARK: Feste Sätze

    /// Kurze, oft gebrauchte Sätze („Läuft.“, „Ist gemacht.“) liegen je Stimme fertig auf der Platte – sofort hörbar.
    /// Je Satz zwei Aufnahmen, abwechselnd benutzt, damit es nicht wie eine Ansage klingt.
    @ObservationIgnored private var phraseMemory: [String: [AVAudioPCMBuffer]] = [:]
    @ObservationIgnored private var phraseTurn: [String: Int] = [:]
    @ObservationIgnored private var prefilling: Task<Void, Never>?
    static let phraseTakes = 2

    private static func phraseFolder(_ v: CloneVoice) -> URL {
        v.file.deletingLastPathComponent().appendingPathComponent("\(v.id)-saetze", isDirectory: true)
    }

    /// Schlüssel: Modell, Stimme (mit Änderungsdatum der Aufnahme), Sprache, Text – nach einem Modellwechsel neu erzeugen.
    private static func phraseKey(_ text: String, _ v: CloneVoice, _ lang: String) -> String {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: v.file.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let raw = "\(hasV3 ? "v3|" : "")\(Int(mtime))|\(lang.prefix(2))|\(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        // stabiler, dateinamentauglicher Hash (FNV-1a)
        var h: UInt64 = 0xcbf29ce484222325
        for b in raw.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    private func phraseTakes(_ key: String, _ v: CloneVoice) -> [AVAudioPCMBuffer] {
        if let m = phraseMemory[key] { return m }
        let dir = Self.phraseFolder(v)
        let list = (0..<Self.phraseTakes).compactMap { i -> AVAudioPCMBuffer? in
            (try? Data(contentsOf: dir.appendingPathComponent("\(key)-\(i).wav"))).flatMap { Self.decodeWAV($0) }
        }
        if !list.isEmpty { phraseMemory[key] = list }
        return list
    }

    /// Fertige Aufnahme dieses Satzes (abwechselnd), falls vorhanden.
    private func cachedPhrase(_ text: String, _ v: CloneVoice, _ lang: String) -> AVAudioPCMBuffer? {
        guard text.count <= 40 else { return nil }
        let key = Self.phraseKey(text, v, lang)
        let takes = phraseTakes(key, v)
        guard !takes.isEmpty else { return nil }
        let i = (phraseTurn[key] ?? Int.random(in: 0..<takes.count)) % takes.count
        phraseTurn[key] = i + 1
        return takes[i]
    }

    /// Feste Sätze der aktiven Stimme im Hintergrund erzeugen – nur in Ruhephasen, ein Satz nach dem anderen.
    func prefillPhrases(_ texts: [String]) {
        guard prefilling == nil, phase == .ready, let v = CloneVoice.voice(for: Personas.activeVoiceID) else { return }
        let lang = Prefs.language
        prefilling = Task { [weak self] in
            defer { self?.prefilling = nil }
            let dir = Self.phraseFolder(v)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for text in texts {
                let spoken = Pronunciation.forClone(lang.hasPrefix("de") ? Anglicisms.apply(text) : text, language: lang)
                let key = Self.phraseKey(spoken, v, lang)
                for i in 0..<Self.phraseTakes {
                    let file = dir.appendingPathComponent("\(key)-\(i).wav")
                    guard !FileManager.default.fileExists(atPath: file.path) else { continue }
                    // Nur, wenn OSKAR gerade weder spricht noch zuhört und der Server eine Weile Ruhe hatte
                    while !Task.isCancelled {
                        guard let self, self.phase == .ready, CloneVoice.voice(for: Personas.activeVoiceID)?.id == v.id else { return }
                        if !SpeechOutput.shared.isSpeaking, !SpeechInput.shared.isHearing, Date().timeIntervalSince(self.lastUse) > 8 { break }
                        try? await Task.sleep(for: .seconds(3))
                    }
                    guard let self, !Task.isCancelled,
                          let data = await self.requestData(spoken, voice: v, emotion: nil, language: lang) else { return }
                    try? data.write(to: file)
                    self.phraseMemory[key] = nil
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    /// Satz in der Stimme erzeugen. nil, wenn der Server (noch) nicht bereit ist – dann spricht die normale Stimme.
    func synthesize(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String, answer: Bool = false) async -> AVAudioPCMBuffer? {
        if process == nil { start() }
        guard phase == .ready else { return nil }
        // Vorab erzeugter fester Satz? Dann sofort (kurze Bestätigungen klingen in jeder Stimmung gleich passend)
        if let hit = cachedPhrase(text, voice, language) { return hit }
        // War der Server lange still, ist das Modell vermutlich ausgelagert – diese Messung nicht mitlernen
        let cold = Date().timeIntervalSince(lastUse) > 120 && warming == nil
        // Läuft gerade das Vorwärmen, kurz darauf warten (es holt genau das ins RAM, was jetzt gebraucht wird)
        if let w = warming { await w.value }
        return await request(text, voice: voice, emotion: emotion, language: language, learn: !cold, answer: answer)
    }

    /// Wie `synthesize`, aber der Anfang kommt schon, während der Rest noch rechnet (`rest` nil = alles in einem Teil).
    /// Der Server fängt nur früh an, wenn der Rest bei seinem gemessenen Tempo rechtzeitig fertig wird.
    func synthesizeEarly(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String) async
        -> (start: AVAudioPCMBuffer, rest: Task<AVAudioPCMBuffer?, Never>?)? {
        if process == nil { start() }
        guard phase == .ready else { return nil }
        if let hit = cachedPhrase(text, voice, language) { return (hit, nil) }
        let cold = Date().timeIntervalSince(lastUse) > 120 && warming == nil
        if let w = warming { await w.value }
        let t0 = Date()
        guard let req = await speakRequest(text, voice: voice, emotion: emotion, language: language, answer: true, stream: true) else { return nil }
        lastUse = Date()
        let reader = PartReader(req)
        guard let (data, more) = await reader.next(), let first = Self.decodeWAV(data) else { return nil }
        let done: @MainActor (Double, Double) -> Void = { [weak self] seconds, share in
            guard let self else { return }
            let took = Date().timeIntervalSince(t0)
            self.lastUse = Date()
            self.lastMs = Int(took * 1000)
            if !cold { self.learnSpeed(text, seconds: seconds, took * share) }
        }
        let firstSeconds = Double(first.frameLength) / first.format.sampleRate
        guard more else { done(firstSeconds, 1); return (first, nil) }
        return (first, Task {
            guard let (data, _) = await reader.next(), let buf = Self.decodeWAV(data) else { return nil }
            // In zwei Teilen kostet es etwa ein Viertel mehr – die folgenden Stücke kommen wieder am Stück
            done(firstSeconds + Double(buf.frameLength) / buf.format.sampleRate, 0.75)
            return buf
        })
    }

    /// Liest die Teile einer laufenden Antwort: 4 Byte Länge, 1 Byte „es folgt noch etwas“, WAV.
    /// Blockweise über einen Delegate – `URLSession.bytes` liefert Byte für Byte und kostet bei Ton über eine Sekunde.
    private final class PartReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let blocks: AsyncStream<Data>
        private let feed: AsyncStream<Data>.Continuation
        private var buffer = Data()

        init(_ req: URLRequest) {
            (blocks, feed) = AsyncStream.makeStream()
            super.init()
            let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
            session.dataTask(with: req).resume()
            session.finishTasksAndInvalidate()
        }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse) async -> URLSession.ResponseDisposition {
            (r as? HTTPURLResponse)?.statusCode == 200 ? .allow : .cancel
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { feed.yield(data) }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { feed.finish() }

        /// Nächster Teil; nil, wenn die Antwort vorher endet. Nie zweimal gleichzeitig aufrufen.
        func next() async -> (Data, Bool)? {
            guard await fill(5) else { return nil }
            let head = [UInt8](buffer.prefix(5))
            let n = (0..<4).reduce(0) { $0 | Int(head[$1]) << (8 * $1) }
            guard n > 44, n < 50_000_000, await fill(5 + n) else { return nil }
            let body = Data(buffer.dropFirst(5).prefix(n))
            buffer = Data(buffer.dropFirst(5 + n))
            return (body, head[4] != 0)
        }

        private func fill(_ n: Int) async -> Bool {
            var it = blocks.makeAsyncIterator()
            while buffer.count < n {
                guard let d = await it.next() else { return false }
                buffer.append(d)
            }
            return true
        }
    }

    /// Laufende Nummer der Antwort – der Server bricht bis zu einer Nummer ab, ein verspätetes Stopp trifft so nie die nächste.
    @ObservationIgnored private var answerNumber = 1

    /// Nutzer hat unterbrochen: die laufende Antwort nicht zu Ende rechnen – sonst wartet die nächste darauf.
    func cancelAnswer() {
        guard phase == .ready, let port, let url = URL(string: "http://127.0.0.1:\(port)/stop") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["answer": answerNumber])
        answerNumber += 1
        URLSession.shared.dataTask(with: req).resume()
    }

    private func request(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String, learn: Bool = false, answer: Bool = false) async -> AVAudioPCMBuffer? {
        let t0 = Date()
        guard let data = await requestData(text, voice: voice, emotion: emotion, language: language, answer: answer) else { return nil }
        let took = Date().timeIntervalSince(t0)
        lastMs = Int(took * 1000)
        let buf = Self.decodeWAV(data)
        if learn { learnSpeed(text, seconds: buf.map { Double($0.frameLength) / $0.format.sampleRate }, took) }
        return buf
    }

    private func requestData(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String, answer: Bool = false) async -> Data? {
        guard let req = await speakRequest(text, voice: voice, emotion: emotion, language: language, answer: answer, stream: false) else { return nil }
        lastUse = Date()
        defer { lastUse = Date() }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    private func speakRequest(_ text: String, voice: CloneVoice, emotion: Emotion?, language: String, answer: Bool, stream: Bool) async -> URLRequest? {
        guard phase == .ready, let port else { return nil }
        guard let url = URL(string: "http://127.0.0.1:\(port)/speak") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue(token, forHTTPHeaderField: "X-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let code = String(language.prefix(2))
        var body: [String: Any] = ["text": text, "ref": voice.file.path, "lang": code == "nb" ? "no" : code,
                                   "exaggeration": Self.livelyExaggeration(emotion), "cfg": 0.5, "steps": Prefs.cloneVoiceSteps,
                                   "answer": answer ? answerNumber : 0, "stream": stream]
        // In dieser Stimmung eingesprochenes Material als Vorlage nehmen (wenn vorhanden)
        let windows = voice.moodWindows(for: emotion)
        if let emotion, !windows.isEmpty { body["mood"] = emotion.rawValue; body["windows"] = windows }
        // Aussprache aus einer muttersprachlichen Vorlage dieser Sprache (falls eingerichtet), Klang bleibt die eigene Stimme
        if let accent = await voice.accentReference(for: code == "nb" ? "no" : code) { body["accent_ref"] = accent.path }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func learnSpeed(_ text: String, seconds: Double?, _ took: Double) {
        // Mitlernen, wie schnell dieser Mac ist und wie lang die Stimme spricht
        let chars = max(text.count, 1)
        // Langsamer werden sofort übernehmen, schneller nur vorsichtig
        // (nur aus normal langen Stücken lernen – kurze und der erste Satz einer neuen Stimme verzerren)
        let measured = took / Self.work(chars)
        if chars >= 30 {
            speedFactor = min(5, max(0.2, measured > speedFactor ? 0.5 * speedFactor + 0.5 * measured : 0.7 * speedFactor + 0.3 * measured))
        }
        #if DEBUG
        print("[OSKAR.Voice] \(chars) Zeichen: \(String(format: "%.2f", took)) s, Faktor \(String(format: "%.2f", speedFactor)), \(String(format: "%.3f", secondsPerChar)) s/Zeichen")
        #endif
        if let seconds, chars >= 20 {
            secondsPerChar = min(0.12, max(0.035, 0.7 * secondsPerChar + 0.3 * seconds / Double(chars)))
        }
    }

    #if DEBUG
    /// OSKAR_VOICE_TEST=<Audiodatei>: Aufnahme normalisieren, Server starten, Sätze erzeugen und abspielen (ohne die Stimmliste zu ändern).
    static func selfTest(ref: String) {
        Task { @MainActor in
            let v = CloneVoice(id: "selftest", name: "Test", consentAt: Date())
            do { try CloneVoice.normalize(URL(fileURLWithPath: ref), to: v.file) } catch { print("[OSKAR.Voice] normalize:", error); return }
            print("[OSKAR.Voice] Referenz normalisiert:", (try? AVAudioFile(forReading: v.file).length).map { "\(Double($0) / 24000) s" } ?? "?")
            let server = CloneVoiceServer.shared
            server.start()
            for _ in 0..<240 where server.phase == .starting { try? await Task.sleep(for: .milliseconds(500)) }
            print("[OSKAR.Voice] Server:", server.phaseText)
            for (t, e) in [("Gleich da.", Emotion.neutral), ("Oh, das ist ja wunderbar geworden!", .begeistert), ("Lass dir ruhig Zeit, wir haben es nicht eilig.", .ruhe)] {
                let t0 = Date()
                let buf = await server.synthesize(t, voice: v, emotion: e, language: "de-DE")
                print("[OSKAR.Voice] \(e.rawValue): \(String(format: "%.2f", Date().timeIntervalSince(t0))) s → \(buf.map { String(format: "%.2f s Audio", Double($0.frameLength) / $0.format.sampleRate) } ?? "nil")")
                if let buf, let out = SpeechOutput.convert(buf) { _ = out }
            }
            // Lückenlos? Lange Antwort wie aus dem Sprachmodell streamen (leise abgespielt)
            CloneVoice.testOverride = v
            SpeechOutput.baseVolume = 0.05
            let answer = "Gute Frage! [freude] Ich habe mal nachgeschaut. Der Teig muss jetzt etwa eine Stunde an einem warmen Ort gehen, am besten abgedeckt mit einem feuchten Tuch. In der Zwischenzeit kannst du die Füllung vorbereiten: Butter weich werden lassen, Zucker und Zimt mischen und die Arbeitsfläche leicht bemehlen. Wenn der Teig sein Volumen ungefähr verdoppelt hat, rollst du ihn rechteckig aus, etwa einen halben Zentimeter dick. Dann die Butter verstreichen, Zimtzucker darüber und von der langen Seite her aufrollen. [ruhe] Lass dir ruhig Zeit dabei, es muss nicht perfekt aussehen."
            let speech = SpeechOutput.shared
            speech.beginStream()
            for word in answer.split(separator: " ", omittingEmptySubsequences: false) {
                speech.appendStream(String(word) + " ")
                try? await Task.sleep(for: .milliseconds(25))
            }
            let t1 = Date()
            await speech.finishStream()
            print("[OSKAR.Voice] Antwort fertig gesprochen (\(String(format: "%.1f", Date().timeIntervalSince(t1))) s nach Textende)")
            CloneVoice.testOverride = nil
            SpeechOutput.baseVolume = 1
            try? FileManager.default.removeItem(at: v.file)
            server.stop()
            print("[OSKAR.Voice] fertig")
        }
    }
    #endif

    /// Ausdruck für ein echtes Stück Rede: Grundwert je Stimmung, plus Grundstimmung, plus Angleichung an den Nutzer,
    /// plus eine Spur Zufall (±0,04) – so klingt kein Satz exakt wie der letzte.
    @MainActor static func livelyExaggeration(_ e: Emotion?) -> Double {
        let v = exaggeration(e) + MoodState.exaggerationOffset + TurnTiming.energyOffset + .random(in: -0.04...0.04)
        return max(0.2, min(0.9, v))
    }

    /// Ausdrucksstärke je Stimmung (Chatterbox: 0 = flach, 1 = sehr lebhaft).
    static func exaggeration(_ e: Emotion?) -> Double {
        switch e ?? .neutral {
        case .neutral: 0.45
        case .freude: 0.6
        case .begeistert: 0.75
        case .ruhe: 0.3
        case .zuneigung: 0.5
        case .neugierig: 0.55
        case .ueberrascht: 0.7
        case .besorgt: 0.45
        case .traurig: 0.35
        }
    }

    /// 16-Bit-PCM-WAV (wie Pythons wave-Modul es schreibt) → Float-Puffer.
    nonisolated static func decodeWAV(_ data: Data) -> AVAudioPCMBuffer? {
        guard data.count > 44, data.prefix(4) == Data("RIFF".utf8) else { return nil }
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 | Int(bytes[o+2]) << 16 | Int(bytes[o+3]) << 24 }
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 }
        var o = 12, rate = 24_000, channels = 1
        while o + 8 <= bytes.count {
            let id = String(decoding: bytes[o..<o+4], as: UTF8.self), size = u32(o + 4)
            if id == "fmt " { channels = u16(o + 10); rate = u32(o + 12) }
            if id == "data" {
                let start = o + 8, end = min(bytes.count, start + size)
                let frames = (end - start) / 2 / max(channels, 1)
                guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate), channels: 1, interleaved: false),
                      let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(max(frames, 1))) else { return nil }
                buf.frameLength = AVAudioFrameCount(frames)
                let dst = buf.floatChannelData![0]
                for i in 0..<frames {
                    let v = Int16(bitPattern: UInt16(u16(start + i * 2 * channels)))
                    dst[i] = Float(v) / 32768
                }
                return buf
            }
            o += 8 + size + (size & 1)
        }
        return nil
    }

    nonisolated static let script = #"""
"""OSKARs lokaler Stimm-Server: klont eine Stimme aus einer Referenzaufnahme (Chatterbox über mlx-audio).

Läuft nur auf 127.0.0.1, verlangt das Token aus OSKAR_VOICE_TOKEN und beendet sich, sobald OSKAR weg ist
(EOF auf stdin oder neuer Elternprozess). Gibt beim Start "[voice] ready on port N" aus.

POST /speak  {"text": "...", "ref": "/pfad/stimme.wav", "lang": "de", "exaggeration": 0.5, "cfg": 0.5,
              "mood": "traurig", "windows": [[12.5, 31.0], ...],   (mood/windows optional: Vorlage aus diesen Abschnitten)
              "accent_ref": "/pfad/muttersprachlich.wav"}          (optional: Aussprache von dort, Klang von ref)
             → audio/wav (16 Bit, Mono, Abtastrate des Modells)
             Mit "stream": true kommt ein langes Stück in zwei Teilen (je 4 Byte Länge, 1 Byte „es folgt noch etwas“, WAV): der Anfang,
             sobald er lang genug ist, um den Rest in Ruhe fertig zu rechnen. Die Satzmelodie entsteht trotzdem am Stück.
POST /stop   {"answer": n} bricht Anfragen bis zur Antwort-Nummer n ab (Nutzer hat unterbrochen) – sonst blockieren sie die nächste.
"""
import io, json, math, os, stat, struct, sys, threading, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def _eof():
    try:
        while os.read(0, 4096):
            pass
    except OSError:
        return
    os._exit(0)


def _parent(start):
    while os.getppid() == start:
        time.sleep(2)
    os._exit(0)


try:
    if stat.S_ISFIFO(os.fstat(0).st_mode):
        threading.Thread(target=_eof, daemon=True).start()
except OSError:
    pass
threading.Thread(target=_parent, args=(os.getppid(),), daemon=True).start()

MODEL = os.environ.get("OSKAR_VOICE_MODEL", "mlx-community/chatterbox-8bit")
TOKEN = os.environ.get("OSKAR_VOICE_TOKEN", "")

print(f"[voice] loading {MODEL}", flush=True)
import mlx.core as mx  # noqa: E402
import numpy as np  # noqa: E402
from mlx_audio.tts.utils import load_model  # noqa: E402

# Modell im Arbeitsspeicher festhalten: lagert macOS es aus, dauert der nächste Satz ein Vielfaches
mx.set_wired_limit(min(int(2.5e9), int(mx.device_info()["max_recommended_working_set_size"])))
mx.set_cache_limit(int(4e8))
model = load_model(MODEL)
RATE = model.sample_rate
lock = threading.Lock()
conds_cache = {}


def _unit(v):
    return v / (mx.linalg.norm(v) + 1e-8)


def analyze(ref):
    """Einmal pro Stimme: Material laden, Sprecher-Fingerabdruck beider Modellteile über das ganze Material mitteln
    (stabilerer Klang) und das typischste 10-s-Fenster bestimmen (Klang am nächsten am Durchschnitt, nicht leise).
    Chatterbox selbst nimmt nur 6–10 s als Vorlage."""
    from mlx_audio.utils import load_audio, resample_audio
    wav = load_audio(ref, sample_rate=RATE)
    if wav.ndim == 2:
        wav = wav.squeeze(0)
    n, win, hop = wav.shape[0], 10 * RATE, 5 * RATE
    a = {"wav": wav, "n": n, "ve": None, "gen": None, "best": None}
    if n <= 14 * RATE:
        return a
    starts = list(range(0, n - win + 1, hop))
    rms = [float(mx.sqrt(mx.mean(wav[s:s + win] ** 2))) for s in starts]
    median = sorted(rms)[len(rms) // 2]
    keep = [s for s, r in zip(starts, rms) if r >= 0.6 * median]
    w16 = [resample_audio(wav[s:s + win], RATE, 16000) for s in keep]
    ve = [_unit(model.ve.embeds_from_wavs([w], sample_rate=16000).mean(axis=0)) for w in w16]
    mean_ve = _unit(mx.stack(ve).mean(axis=0))
    scores = [float(mx.sum(v * mean_ve)) for v in ve]
    order = sorted(range(len(keep)), key=lambda i: -scores[i])
    a["ve"], a["best"] = mean_ve, (keep[order[0]], keep[order[0]] + win)
    try:
        top = order[: min(8, len(order))]
        xs = [model.s3gen.speaker_encoder.inference(mx.expand_dims(w16[i], 0)) for i in top]
        x = mx.stack(xs).mean(axis=0)
        a["gen"] = x / (mx.linalg.norm(x) + 1e-8)
    except Exception as e:
        print(f"[voice] gen-Fingerabdruck: {e}", flush=True)
    print(f"[voice] Material {n / RATE:.0f} s, {len(keep)} Fenster, Vorlage ab {a['best'][0] / RATE:.0f} s", flush=True)
    return a


def mood_window(a, windows):
    """Vorlage aus den Abschnitten einer Stimmung: das lauteste, gut verständliche Stück (4–10 s) darin.
    None, wenn die Abschnitte zu kurz sind."""
    wav, n = a["wav"], a["n"]
    best, best_score = None, -1.0
    for w in windows or []:
        s0, s1 = max(0, int(float(w[0]) * RATE)), min(n, int(float(w[1]) * RATE))
        if s1 - s0 < 4 * RATE:
            continue
        span = min(10 * RATE, s1 - s0)
        for s in range(s0, s1 - span + 1, max(1, RATE * 2)):
            seg = wav[s:s + span]
            score = float(mx.sqrt(mx.mean(seg ** 2))) * (span / (10 * RATE)) ** 0.5  # längere Stücke leicht bevorzugen
            if score > best_score:
                best, best_score = (s, s + span), score
    return best


def build_conds(a, exaggeration, window):
    """Vorlage (Klang, Sprechweise) aus `window`, Sprecher-Fingerabdruck aus dem ganzen Material."""
    wav = a["wav"]
    seg = wav if window is None else wav[window[0]:window[1]]
    c = model.prepare_conditionals(seg, RATE, exaggeration)
    if a["ve"] is not None:
        c.t3.speaker_emb = mx.expand_dims(a["ve"] * mx.linalg.norm(c.t3.speaker_emb), 0).astype(c.t3.speaker_emb.dtype)
    if a["gen"] is not None and "embedding" in c.gen:
        ref_norm = mx.linalg.norm(c.gen["embedding"])
        c.gen["embedding"] = (a["gen"] * ref_norm).astype(c.gen["embedding"].dtype)
    mx.eval(c.t3.speaker_emb, *[v for v in c.gen.values() if isinstance(v, mx.array)])
    return c


analysis = {}


def conditionals(ref, exaggeration, mood=None, windows=None):
    """Vorlage je Stimme und Stimmung zwischenspeichern; nur die zuletzt genutzte Stimme bleibt warm."""
    vkey = (ref, os.path.getmtime(ref))
    if vkey not in analysis:
        analysis.clear(); conds_cache.clear()
        analysis[vkey] = analyze(ref)
    a = analysis[vkey]
    window = mood_window(a, windows) if mood and windows else None
    key = (vkey, mood if window else None)
    c = conds_cache.get(key)
    if c is None:
        c = build_conds(a, exaggeration, window or a["best"])
        conds_cache[key] = c
        if window:
            print(f"[voice] Stimmung {mood}: Vorlage {window[0] / RATE:.1f}–{window[1] / RATE:.1f} s", flush=True)
    return c


accent_cache = {}


def with_accent(conds, accent_ref, exaggeration):
    """Aussprache von einer muttersprachlichen Vorlage, Klang von der eigenen Stimme: T3 (Text → Sprach-Bausteine,
    bestimmt Aussprache, Akzent, Satzmelodie) bekommt die Vorlage `accent_ref`, S3Gen (Bausteine → Klang) bleibt
    bei der geklonten Stimme."""
    import copy
    from mlx_audio.utils import load_audio
    key = (accent_ref, os.path.getmtime(accent_ref))
    t3 = accent_cache.get(key)
    if t3 is None:
        accent_cache.clear()
        wav = load_audio(accent_ref, sample_rate=RATE)
        if wav.ndim == 2:
            wav = wav.squeeze(0)
        t3 = model.prepare_conditionals(wav[: 10 * RATE], RATE, exaggeration).t3
        mx.eval(t3.speaker_emb)
        accent_cache[key] = t3
        print(f"[voice] Aussprache-Vorlage geladen ({wav.shape[0] / RATE:.0f} s)", flush=True)
    merged = copy.copy(conds)
    merged.t3 = copy.copy(t3)
    if hasattr(conds.t3, "emotion_adv"):
        merged.t3.emotion_adv = conds.t3.emotion_adv
    return merged


def _join(x, y, n):
    """Zwei Stücke gleichmäßig (Equal-Power) überblenden – kein harter Schnitt."""
    n = min(n, len(x), len(y))
    if n <= 0:
        return np.concatenate([x, y])
    t = np.linspace(0, np.pi / 2, n, dtype=np.float32)
    mid = x[-n:] * np.cos(t) + y[:n] * np.sin(t)
    return np.concatenate([x[:-n], mid, y[n:]])


def tighten(a, max_gap=0.34, xfade=0.03, head=True, tail=True):
    """Chatterbox macht zwischen Sätzen im Stück oft lange Pausen. Pausen über max_gap kürzen – aber weich überblendet
    (30 ms), und nur in echter Stille; Ausklang und Atem davor/danach bleiben ganz. Ränder nur grob kürzen (0,25 s davor,
    0,45 s danach) – den sanften Ausklang am Ende macht OSKAR selbst. head/tail=False: dort geht der Satz weiter, nichts kürzen."""
    f = RATE // 100
    n = len(a) // f
    if n < 10:
        return a
    rms = np.sqrt((a[: n * f].reshape(n, f) ** 2).mean(axis=1))
    peak = float(np.percentile(rms, 95))
    quiet = rms < max(peak * 0.01, 10 ** (-60 / 20))   # ~ -40 dB unter der Sprache: echte Stille, kein Atem
    loud = ~quiet
    idx = np.where(loud)[0]
    if len(idx) == 0:
        return a
    first, last = max(0, idx[0] - 25) if head else 0, min(n, idx[-1] + 1 + 45) if tail else n
    keep = int(max_gap * 100)
    pieces, cur, i = [], first, first
    while i < last:
        if quiet[i]:
            j = i
            while j < last and quiet[j]:
                j += 1
            if j - i > keep and i > first and j < last:
                # Mitte der Stille entfernen: je die Hälfte stehen lassen, an der Naht überblenden
                cut_a, cut_b = i + keep // 2, j - keep // 2
                pieces.append(a[cur * f: cut_a * f])
                cur = cut_b
            i = j
        else:
            i += 1
    pieces.append(a[cur * f: min(len(a), last * f) if tail else len(a)])
    out = pieces[0]
    for p in pieces[1:]:
        out = _join(out, p, int(xfade * RATE))
    return out.astype(np.float32)


def shorter_gen(conds, secs):
    """Klang-Vorlage des Vokoders auf `secs` Sekunden kürzen (25 Token/s, 50 Mel-Frames/s). Der Vokoder rechnet die Vorlage
    bei jedem Satz mit: 6 statt 10 s sparen ~25 % Rechenzeit, im Blindvergleich ohne hörbaren Verlust."""
    if secs >= 10 or conds is None or "prompt_token" not in conds.gen:
        return conds
    import copy
    k = max(50, int(secs * 25))
    g = dict(conds.gen)
    if g["prompt_token"].shape[1] <= k:
        return conds
    g["prompt_token"] = g["prompt_token"][:, :k]
    g["prompt_token_len"] = mx.array([k])
    g["prompt_feat"] = g["prompt_feat"][:, : 2 * k, :]
    g["prompt_feat_len"] = mx.array([2 * k])
    c = copy.copy(conds)
    c.gen = g
    return c


def speed_up_flow():
    """Klangteil durchgehend in halber Genauigkeit rechnen – die Bibliothek fällt sonst unbemerkt auf volle zurück. Die leere
    Aufmerksamkeits-Maske entfällt. Gemessen: doppelt so schnell, Abweichung -58 dB (unhörbar)."""
    import mlx_audio.tts.models.chatterbox.s3gen.decoder as decoder_module
    half, full = mx.float16, mx.float32
    dec = model.s3gen.flow.decoder
    est = dec.estimator
    est.set_dtype(half)
    decoder_module.mask_to_bias = lambda mask, dtype: None
    embed = est.time_embeddings
    est.time_embeddings = lambda t: embed(t.astype(full)).astype(half)

    def solve(x, t_span, mu, mask, spks, cond):
        pair = lambda v: mx.concatenate([v, mx.zeros_like(v)], axis=0).astype(half)
        mu, spks, cond = pair(mu), pair(spks), pair(cond)
        mask = mx.concatenate([mask, mask], axis=0).astype(half)
        x, ts, rate = x.astype(full), t_span.tolist(), dec.inference_cfg_rate
        for now, then in zip(ts, ts[1:]):
            d = est(mx.concatenate([x, x], axis=0).astype(half), mask, mu, mx.array([now, now]), spks, cond).astype(full)
            x = x + (then - now) * ((1 + rate) * d[:1] - rate * d[1:])
            mx.async_eval(x)
        return x

    object.__setattr__(dec, "solve_euler", solve)


def speech_tokens(text, lang, cond, cfg, limit, temperature=0.8, penalty=1.2, min_p=0.05):
    """Text → Sprach-Bausteine, einer nach dem anderen. Rechnet wie T3.inference der Bibliothek, aber ohne Leerlauf: der
    nächste Baustein entsteht schon, während der vorige geprüft wird."""
    from mlx_audio.lm.models.cache import make_prompt_cache
    t3 = model.t3
    hp = t3.hp
    ids = model._tokenize_text(text, lang)
    edge = lambda v: mx.full((2, 1), v, dtype=mx.int32)
    ids = mx.concatenate([edge(hp.start_text_token), mx.concatenate([ids, ids], axis=0), edge(hp.stop_text_token)], axis=1)
    x = t3._prepare_inference_context(t3_cond=cond, text_tokens=ids, cfg_weight=max(cfg, 1e-6)).astype(mx.float16)
    cache = make_prompt_cache(t3.tfmr)
    every = mx.arange(hp.speech_tokens_dict_size)

    def step(x, seen):
        h = t3.tfmr.model(inputs=None, input_embeddings=x, cache=cache)
        l = t3.speech_head(h[:, -1:, :]).squeeze(1).astype(mx.float32)
        l = l[0:1] + cfg * (l[0:1] - l[1:2])
        l = mx.where(seen, mx.where(l < 0, l * penalty, l / penalty), l)
        l = l - mx.logsumexp(l, axis=-1, keepdims=True)
        l = mx.where(l < mx.max(l, axis=-1, keepdims=True) + math.log(min_p), -mx.inf, l)
        y = mx.random.categorical(l / temperature)
        return y, seen | (every == y)

    y, seen = step(x, every == hp.start_speech_token)
    mx.async_eval(y, seen)
    for n in range(limit):
        e = (t3.speech_emb(y[None]) + t3.speech_pos_emb.get_fixed_embedding(n + 1)).astype(mx.float16)
        following, seen = step(mx.concatenate([e, e], axis=0), seen)
        mx.async_eval(following, seen)
        token = int(y.item())
        if token == hp.stop_speech_token:
            return
        if token < 6561:
            yield token
        y = following


# Wie schnell dieser Mac gerade ist: Bausteine je Sekunde, Sekunden Klangteil je Baustein (samt Vorlage)
pace = {"tokens": None, "sound": None}


def _learn(key, value):
    pace[key] = value if pace[key] is None else 0.5 * pace[key] + 0.5 * value


def render_sound(tokens, conds, final):
    """Sprach-Bausteine → Ton. final=False: der Satz geht noch weiter (die letzten drei Bausteine sind nur Vorausschau)."""
    t0 = time.time()
    s3 = model.s3gen
    mel = s3.flow_inference(mx.array(tokens)[None], ref_dict=conds.gen, finalize=final)
    wav = np.array(s3.hift_inference(mel)[0].astype(mx.float32)).reshape(-1).astype(np.float32)
    fade = np.array(s3.trim_fade)
    if len(wav) >= len(fade):
        wav[: len(fade)] *= fade
    _learn("sound", (time.time() - t0) / (len(tokens) + conds.gen["prompt_token"].shape[1]))
    return wav


def quiet_cut(a, window=0.7):
    """Leiseste Stelle im letzten Stück – dort stoßen Anfang und Rest aneinander."""
    f = RATE // 100
    n = len(a) // f
    rms = np.sqrt((a[: n * f].reshape(n, f) ** 2).mean(axis=1))
    smooth = np.convolve(rms, np.ones(3) / 3, mode="same")
    lo, hi = max(1, n - int(window * 100)), n - 3
    return (lo + int(np.argmin(smooth[lo:hi]))) * f + f // 2


stopped = 0   # Antworten bis zu dieser Nummer sind abgebrochen


class Stopped(Exception):
    pass


def synth(text, ref, lang, exaggeration, cfg, steps=10, mood=None, windows=None, accent_ref=None, stream=False, answer=0):
    """Liefert (Ton, folgt noch etwas): den Text in einem Teil, mit stream=True bei Bedarf in zwei."""
    # „Fein“ (10 Schritte) nimmt die volle Klang-Vorlage: trifft die Stimme messbar besser, rechnet aber etwa doppelt so lang
    gen_secs = 10 if steps >= 10 else 6
    def check():
        if answer and answer <= stopped:
            raise Stopped("abgebrochen")

    with lock:
        check()
        model.s3gen.flow.n_timesteps = max(2, min(10, steps))
        conds = conditionals(ref, exaggeration, mood, windows)
        if accent_ref and os.path.exists(accent_ref):
            conds = with_accent(conds, accent_ref, exaggeration)
        conds.t3.emotion_adv = mx.ones((1, 1, 1)) * exaggeration
        conds = shorter_gen(conds, gen_secs)
        prompt = conds.gen["prompt_token"].shape[1]
        tokens, cut, early = [], 0, None
        expected = 1.6 * len(text) + 10
        t0 = time.time()
        waited = 0.0
        # Obergrenze: redet das Modell nach dem Satz wirr weiter, ist irgendwann Schluss
        for token in speech_tokens(text, lang, conds.t3, cfg, limit=min(1000, 80 + 5 * len(text))):
            check()
            tokens.append(token)
            n = len(tokens)
            if not stream or early is not None or n < 40 or n % 5 or pace["sound"] is None:
                continue
            # Reicht der Ton bis hierher, um den Rest fertig zu rechnen? (30 % Sicherheit; mindestens 1 s muss noch kommen)
            total = max(expected, n + 25)
            rest = (total - n) * (time.time() - t0) / n + pace["sound"] * (total + prompt)
            if expected - n < 25 or n / 25 - 0.8 < 1.3 * rest:
                continue
            t1 = time.time()
            early = render_sound(tokens, conds, final=False)
            cut = quiet_cut(early)
            waited = time.time() - t1
            yield tighten(early[:cut], tail=False), True
        if not tokens:
            raise ValueError("Kein Ton entstanden")
        _learn("tokens", len(tokens) / max(1e-3, time.time() - t0 - waited))
        check()
        audio = render_sound(tokens, conds, final=True)
        mx.clear_cache()
        if early is None:
            yield tighten(audio), False
        else:
            # Naht: 10 ms vom Anfang in den fertig gerechneten Satz überblenden
            n = min(RATE // 100, len(early) - cut, len(audio) - cut)
            rest = audio[cut:].copy()
            if n > 0:
                t = np.linspace(0, 1, n, dtype=np.float32)
                rest[:n] = early[cut: cut + n] * (1 - t) + rest[:n] * t
            yield tighten(rest, head=False), False


def to_wav(audio):
    pcm = (np.clip(audio, -1, 1) * 32767).astype(np.int16)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(pcm.tobytes())
    return buf.getvalue()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _reply(self, code, body, kind="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.headers.get("X-Token") != TOKEN:
            return self._reply(403, b"{}")
        self._reply(200, json.dumps({"model": MODEL, "rate": RATE}).encode())

    def do_POST(self):
        global stopped
        if self.headers.get("X-Token") != TOKEN or self.path not in ("/speak", "/stop"):
            return self._reply(403, b"{}")
        if self.path == "/stop":
            stopped = max(stopped, int(json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))["answer"]))
            return self._reply(200, b"{}")
        sent = False
        try:
            req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            t0 = time.time()
            stream = bool(req.get("stream"))
            parts = synth(req["text"], req["ref"], req.get("lang", "de"),
                          float(req.get("exaggeration", 0.5)), float(req.get("cfg", 0.5)), int(req.get("steps", 10)),
                          req.get("mood"), req.get("windows"), req.get("accent_ref"), stream,
                          int(req.get("answer") or 0))
            if not stream:
                wav = to_wav(next(parts)[0])
                parts.close()
                print(f"[voice] {len(req['text'])} Zeichen in {time.time() - t0:.2f} s", flush=True)
                return self._reply(200, wav, "audio/wav")
            audio, more = next(parts)
            first = to_wav(audio)
            at = time.time() - t0
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Connection", "close")
            self.end_headers()
            sent = True
            self.wfile.write(struct.pack("<IB", len(first), more) + first)
            self.wfile.flush()
            for audio, more in parts:
                wav = to_wav(audio)
                self.wfile.write(struct.pack("<IB", len(wav), more) + wav)
            print(f"[voice] {len(req['text'])} Zeichen: Anfang nach {at:.2f} s, fertig nach {time.time() - t0:.2f} s", flush=True)
        except Stopped:
            if sent:
                self.close_connection = True
            else:
                self._reply(499, b"{}")
        except Exception as e:  # Fehler an OSKAR melden, Server bleibt stehen
            print(f"[voice] error: {e}", flush=True)
            if sent:
                self.close_connection = True   # Antwort läuft schon – OSKAR merkt am fehlenden Ende, dass etwas fehlt
                return
            self._reply(500, json.dumps({"error": str(e)}).encode())


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
# Aufwärmen, damit der erste echte Satz nicht die Kompilierung bezahlt
speed_up_flow()
try:
    if os.environ.get("OSKAR_VOICE_WARM"):
        for text in ("Hallo.", "Schön, dass du da bist."):   # der zweite Satz misst das echte Tempo
            pace.update(tokens=None, sound=None)
            list(synth(text, os.environ["OSKAR_VOICE_WARM"], "de", 0.5, 0.5, steps=6))
except Exception as e:
    print(f"[voice] warmup: {e}", flush=True)
print(f"[voice] ready on port {server.server_address[1]}", flush=True)
server.serve_forever()
"""#
}
#endif
