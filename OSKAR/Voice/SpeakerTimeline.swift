import Accelerate
import AVFoundation
#if canImport(SherpaOnnxC)
import SherpaOnnxC
#endif

/// Stimmabdruck: macht aus ein, zwei Sekunden Sprache einen Vektor, der bei derselben Person ähnlich ausfällt –
/// egal, was sie sagt. Modell: WeSpeaker ResNet34-LM über sherpa-onnx, komplett auf dem Gerät.
/// `Tools/fetch-speaker-id.sh` lädt es nach `OSKAR/Resources/SpeakerID/`; ohne Modell fehlt die Funktion einfach.
///
/// Gewählt nach Messung (Dez 2026, zehn echte und vier synthetische Stimmen, 1,5-s-Fenster): Redet jemand anderes
/// hörbar mit, trennte es gleich gut oder besser als CAM++ und ERes2Net.
final class SpeakerModel: @unchecked Sendable {
    static let shared = SpeakerModel()
    static let rate = 16_000.0
    /// Gehört zum gespeicherten Abdruck – Vektoren verschiedener Modelle sind nicht vergleichbar.
    static let id = "wespeaker-resnet34-lm"

    static var modelURL: URL? { Bundle.main.url(forResource: "SpeakerID", withExtension: "onnx") }
    static var isAvailable: Bool {
        #if canImport(SherpaOnnxC)
        return modelURL != nil
        #else
        return false
        #endif
    }

    private let lock = NSLock()
    #if canImport(SherpaOnnxC)
    private var extractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper?
    #endif

    /// Lädt das Modell, falls nötig (wenige Hundertstelsekunden). false = geht nicht.
    @discardableResult
    func load(from url: URL? = modelURL) -> Bool {
        lock.withLock { loadLocked(url) }
    }

    private func loadLocked(_ url: URL?) -> Bool {
        #if canImport(SherpaOnnxC)
        if extractor != nil { return true }
        guard let url else { return false }
        extractor = autoreleasepool {
            var config = sherpaOnnxSpeakerEmbeddingExtractorConfig(model: url.path, numThreads: 2)
            let e = SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: &config)
            return e.impl == nil ? nil : e
        }
        return extractor != nil
        #else
        return false
        #endif
    }

    /// Abdruck (Länge 1) von 16-kHz-Mono-Ton, nil ohne Modell oder bei zu wenig Ton. Nicht auf dem Audio-Thread aufrufen.
    func embedding(_ samples: [Float]) -> [Float]? {
        #if canImport(SherpaOnnxC)
        guard samples.count >= Int(Self.rate * 0.3) else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard loadLocked(Self.modelURL), let extractor else { return nil }
        let stream = extractor.createStream()
        stream.acceptWaveform(samples: samples, sampleRate: Int(Self.rate))
        stream.inputFinished()
        return Self.normalized(extractor.compute(stream: stream))
        #else
        return nil
        #endif
    }

    static func normalized(_ v: [Float]) -> [Float]? {
        let length = sqrt(vDSP.sumOfSquares(v))
        return length > 0 && length.isFinite ? vDSP.divide(v, length) : nil
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count ? vDSP.dot(a, b) : -1 }
}

/// Wer hat wann gesprochen? Läuft neben der Spracherkennung auf demselben Ton mit und vergleicht jedes kurze Fenster
/// mit den bekannten Stimmen. Der Ton selbst bleibt unangetastet: Aussortiert werden erst die erkannten Wörter.
/// (Apples Geräuschfilter AUSoundIsolation vor der Erkennung machte die Texte in allen Messungen schlechter.)
final class SpeakerTimeline: @unchecked Sendable {
    /// Fensterlänge: kürzer trennt die Stimmen schlechter, länger verschmiert schnelle Sprecherwechsel.
    static let window = 1.5
    static let hop = 0.3
    /// Ab hier gilt ein Fenster als bekannte bzw. sicher als fremde Stimme; dazwischen entscheiden die Nachbarwörter.
    static let known: Float = 0.38
    static let foreign: Float = 0.27
    /// Weiter weg von der Fenstermitte sagt ein Fenster nichts mehr über ein Wort.
    private static let reach = 0.62

    struct Word: Equatable {
        var text: String
        var start: Double
        var end: Double
        var middle: Double { (start + end) / 2 }
    }

    /// Nach jedem bewerteten Fenster (Hintergrund-Thread).
    var onScore: (() -> Void)?

    private let score: ([Float]) -> Float?
    private let queue = DispatchQueue(label: "oskar.speaker", qos: .userInitiated)
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    /// Zeit des ersten Werts in `samples` (in Werten seit Beginn).
    private var offset = 0
    private var nextEnd = Int(SpeakerModel.rate * 0.9)
    private var waiting = 0
    private var scores: [(middle: Double, value: Float)] = []

    /// `score`: Ähnlichkeit mit der ähnlichsten bekannten Stimme.
    init(score: @escaping ([Float]) -> Float?) { self.score = score }

    /// Beste Ähnlichkeit bisher.
    var best: Float { lock.withLock { scores.map(\.value).max() ?? -1 } }

    /// Audio-Thread: Ton anhängen; gerechnet wird auf der eigenen Queue.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        guard let new = Self.mono16k(buffer, &converter) else { lock.unlock(); return }
        samples += new
        var due: [(audio: [Float], middle: Double)] = []
        while offset + samples.count >= nextEnd {
            // Kommt das Gerät nicht nach, lieber ein Fenster auslassen als immer weiter zurückfallen
            if waiting < 4 { due.append(cut(to: nextEnd)); waiting += 1 }
            nextEnd += Int(Self.hop * SpeakerModel.rate)
        }
        let keep = Int((Self.window + Self.hop) * SpeakerModel.rate)
        if samples.count > keep * 2 { offset += samples.count - keep; samples.removeFirst(samples.count - keep) }
        lock.unlock()
        for d in due { rate(d.audio, middle: d.middle) }
    }

    /// Ton zu Ende: Rest bewerten und warten, bis alles gerechnet ist.
    func finish() async {
        lock.lock()
        let end = offset + samples.count
        let rest = end > nextEnd - Int(Self.hop * SpeakerModel.rate) + 1600 || scores.isEmpty ? cut(to: end) : nil
        if rest != nil { waiting += 1 }
        lock.unlock()
        if let rest { rate(rest.audio, middle: rest.middle) }
        await withCheckedContinuation { c in queue.async { c.resume() } }
    }

    private func cut(to end: Int) -> (audio: [Float], middle: Double) {
        let from = max(offset, end - Int(Self.window * SpeakerModel.rate))
        return (Array(samples[(from - offset)..<(end - offset)]), Double(from + end) / 2 / SpeakerModel.rate)
    }

    private func rate(_ audio: [Float], middle: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            let speech = Self.speech(in: audio)
            let value = speech.isEmpty ? nil : self.score(speech).map { $0 + Self.shortBonus(speech.count) }
            self.lock.withLock {
                self.waiting -= 1
                if let value { self.scores.append((middle, value)) }
            }
            if value != nil { self.onScore?() }
        }
    }

    /// Ein einzelnes „Stopp“ oder „Ja“ gibt weniger her: Bei 0,4 s Sprache fällt die eigene Stimme im Mittel auf 0,34,
    /// fremde bleiben zu 99 % unter 0,27. Der Ausgleich hält beides auf den richtigen Seiten der Schwellen.
    static func shortBonus(_ samples: Int) -> Float {
        let seconds = Float(samples) / Float(SpeakerModel.rate)
        return max(0, min(0.1, (0.9 - seconds) * 0.2))
    }

    // MARK: Wörter zuordnen

    /// Ähnlichkeit an einer Stelle: gewichtetes Mittel der Fenster ringsum, nil = (noch) nicht bewertet.
    func similarity(at time: Double) -> Float? {
        let near = lock.withLock { scores.filter { abs($0.middle - time) <= Self.reach } }
        guard !near.isEmpty else { return nil }
        var sum: Float = 0, weights: Float = 0
        for n in near {
            let w = Float(pow(1 - abs(n.middle - time) / (Self.reach * 1.1), 2))
            sum += n.value * w; weights += w
        }
        return sum / weights
    }

    /// Welche Wörter stammen von einer bekannten Stimme? nil = noch offen (zu neu).
    /// Unklare Stellen richten sich nach dem nächsten klaren Wort im selben Atemzug; ohne eines gilt `unclear`.
    /// `final`: Es kommt keine Bewertung mehr – auch Offenes wird entschieden.
    func belongs(_ words: [Word], unclear: Bool, final: Bool) -> [Bool?] {
        let values = words.map { similarity(at: $0.middle) }
        let clear: [Bool?] = values.map { v in v.flatMap { $0 >= Self.known ? true : $0 < Self.foreign ? false : nil } }
        return words.indices.map { i in
            guard values[i] != nil || final else { return nil }
            if let c = clear[i] { return c }
            var nearest: (gap: Double, known: Bool)?
            for (j, c) in clear.enumerated() {
                guard let c else { continue }
                let gap = abs(words[j].middle - words[i].middle)
                if gap < 2, gap < (nearest?.gap ?? .infinity) { nearest = (gap, c) }
            }
            return nearest?.known ?? unclear
        }
    }

    // MARK: Ton

    /// Nur die Teile mit Stimme (20-ms-Rahmen über dem Grundpegel des Fensters) – Stille verwässert den Abdruck.
    static func speech(in audio: [Float]) -> [Float] {
        let n = 320
        guard audio.count >= n else { return [] }
        let levels = stride(from: 0, through: audio.count - n, by: n).map { vDSP.rootMeanSquare(audio[$0..<($0 + n)]) }
        let loud = levels.sorted()[levels.count * 9 / 10]
        guard loud > 0.0005 else { return [] }   // praktisch still
        var out: [Float] = []
        out.reserveCapacity(audio.count)
        for (i, l) in levels.enumerated() {
            // Rand mitnehmen, damit Silben nicht zerhackt werden
            let near = levels[max(0, i - 3)...min(levels.count - 1, i + 3)].max() ?? l
            if near > loud * 0.12 { out += audio[(i * n)..<((i + 1) * n)] }
        }
        return out
    }

    /// Erster Kanal in 16 kHz. Der Umwandler wird zwischen den Aufrufen behalten (sonst knackst es an den Nahtstellen).
    static func mono16k(_ buffer: AVAudioPCMBuffer, _ converter: inout AVAudioConverter?) -> [Float]? {
        guard buffer.frameLength > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SpeakerModel.rate, channels: 1, interleaved: false) else { return nil }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            // Mehrkanal-Mikrofone (Echounterdrückung liefert mehrere Kanäle): nur den ersten nehmen
            if buffer.format.channelCount > 1 { converter?.channelMap = [0] }
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * SpeakerModel.rate / buffer.format.sampleRate).rounded(.up)) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }
}
