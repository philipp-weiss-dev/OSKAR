#if os(macOS)
import AVFoundation

/// Stimmprobe für Haru: eigene Datei aus den Einstellungen – oder OSKARs aktuelle Stimme, einmal als WAV
/// gerendert (~20 s), damit Haru wie OSKAR klingt. Ohne beides nimmt der Server seine Standardstimme (falls vorhanden).
@MainActor
enum HaruVoice {
    private static let sampleDE = """
    Hallo, ich bin Oskar. Schön, dass du da bist. Ich höre dir gern zu und erzähle dir, was ich so weiß. \
    Heute ist ein ruhiger Tag: Draußen zieht ein leichter Wind über die Dächer, und irgendwo läuft leise Musik. \
    Wenn du magst, plaudern wir einfach ein bisschen, über deinen Tag, über Pläne fürs Wochenende \
    oder über das, was dich gerade beschäftigt. Ich bin jedenfalls neugierig, wie es dir geht. \
    Und falls du eine Frage hast, frag ruhig, dafür bin ich ja da.
    """
    private static let sampleEN = """
    Hi, I'm Oskar. Good to have you here. I like listening, and I'm happy to share what I know. \
    It's a quiet day: a light wind is moving over the rooftops, and somewhere some music is playing softly. \
    If you like, we can just chat for a while, about your day, your plans for the weekend, \
    or whatever is on your mind right now. I'm curious how you're doing. \
    And if you have a question, just ask, that's what I'm here for.
    """

    /// Pfad für START.reference_path oder nil (= Standardstimme des Servers).
    static func referencePath(language: String) async -> String? {
        let custom = (Prefs.haruVoicePath as NSString).expandingTildeInPath
        if !custom.isEmpty {
            if FileManager.default.fileExists(atPath: custom) { return custom }
            SpotifyService.log("Haru: Stimmprobe \(custom) fehlt – nehme OSKARs Stimme.")
        }
        return await oskarVoice(language: language)
    }

    /// Ordner für die gerenderte Stimme.
    static var cacheFolder: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR/Haru", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Gerenderte OSKAR-Stimmen verwerfen (z. B. nach Stimmwechsel – neue wird beim nächsten Gespräch erzeugt).
    static func clearCache() {
        try? FileManager.default.removeItem(at: cacheFolder)
    }

    /// Welche OSKAR-Stimme gerade gilt (für Anzeige und Cache-Schlüssel).
    static func currentVoice(language: String) -> (key: String, label: String) {
        let locale = language == "de" ? "de-DE" : (Prefs.language.hasPrefix(language) ? Prefs.language : language)
        if SpeechOutput.useThorsten(for: locale) {
            let kokoro = ThorstenVoice.kokoroDir != nil
            return ("thorsten-\(kokoro ? "kokoro" : "piper")", "Thorsten (\(kokoro ? "Kokoro" : "Piper"))")
        }
        guard let v = SpeechOutput.appleVoice(for: locale) else { return ("none", "keine") }
        return (v.identifier, "\(v.name) (\(SpeechOutput.qualityLabel(v)))")
    }

    static func oskarVoice(language: String) async -> String? {
        let voice = currentVoice(language: language)
        guard voice.key != "none" else { return nil }
        let safe = voice.key.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let url = cacheFolder.appendingPathComponent("oskar-\(language)-\(safe).wav")
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 48_000 {
            return url.path
        }
        let text = language == "de" ? sampleDE : sampleEN
        let ok: Bool
        if voice.key.hasPrefix("thorsten") {
            ok = await renderThorsten(text, to: url)
        } else if let v = AVSpeechSynthesisVoice(identifier: voice.key) {
            ok = await renderApple(text, voice: v, to: url)
        } else {
            ok = false
        }
        if ok {
            SpotifyService.log("Haru: OSKAR-Stimme \(voice.label) als Stimmprobe gerendert → \(url.lastPathComponent)")
            return url.path
        }
        try? FileManager.default.removeItem(at: url)
        SpotifyService.log("Haru: OSKAR-Stimme ließ sich nicht rendern – Standardstimme des Servers.")
        return nil
    }

    // MARK: Thorsten (CC0)

    private static func renderThorsten(_ text: String, to url: URL) async -> Bool {
        var buffers: [AVAudioPCMBuffer] = []
        for (_, sentence) in SpeechOutput.sentences(text) {
            if let b = await ThorstenVoice.shared.synthesize(sentence, speed: 1.0) { buffers.append(b) }
        }
        guard let format = buffers.first?.format else { return false }
        return write(buffers.filter { $0.format == format }, format: format, to: url, pause: 0.25)
    }

    // MARK: Apple-Stimme

    private final class Collector: @unchecked Sendable {
        var buffers: [AVAudioPCMBuffer] = []
        var done = false
    }
    private static var synth: AVSpeechSynthesizer?

    private static func renderApple(_ text: String, voice: AVSpeechSynthesisVoice, to url: URL) async -> Bool {
        let s = AVSpeechSynthesizer()
        synth = s
        defer { synth = nil }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(Prefs.speechRate)
        let collector = Collector()
        let buffers: [AVAudioPCMBuffer] = await withCheckedContinuation { cont in
            let finish: () -> Void = {
                guard !collector.done else { return }
                collector.done = true
                cont.resume(returning: collector.buffers)
            }
            s.write(u) { buffer in
                DispatchQueue.main.async {
                    guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                    if pcm.frameLength == 0 { finish() } else { collector.buffers.append(pcm) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { finish() }
        }
        guard let format = buffers.first?.format else { return false }
        return write(buffers.filter { $0.format == format }, format: format, to: url, pause: 0)
    }

    // MARK: WAV

    /// 16-Bit-WAV schreiben (liest soundfile auf Haru-Seite ohne ffmpeg).
    private static func write(_ buffers: [AVAudioPCMBuffer], format: AVAudioFormat, to url: URL, pause: Double) -> Bool {
        let total = buffers.reduce(0) { $0 + Double($1.frameLength) } / format.sampleRate
        guard total >= 4 else { return false }
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                       AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            let gap = AVAudioFrameCount(format.sampleRate * pause)
            for (i, b) in buffers.enumerated() {
                try file.write(from: b)
                if gap > 0, i < buffers.count - 1, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: gap) {
                    silence.frameLength = gap
                    // frisch angelegte Puffer sind nicht garantiert genullt
                    if let f = silence.floatChannelData { for c in 0..<Int(format.channelCount) { f[c].update(repeating: 0, count: Int(gap)) } }
                    if let s = silence.int16ChannelData { for c in 0..<Int(format.channelCount) { s[c].update(repeating: 0, count: Int(gap)) } }
                    try file.write(from: silence)
                }
            }
            return true
        } catch {
            SpotifyService.log("Haru: WAV schreiben fehlgeschlagen – \(error.localizedDescription)")
            return false
        }
    }
}
#endif
