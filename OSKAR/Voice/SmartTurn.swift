import Accelerate
import AVFoundation
import CoreML

/// Die letzten 8 Sekunden Mikrofon als 16 kHz mono – fürs akustische Turn-Ende (Audio-Thread schreibt, Hauptthread liest).
final class TurnAudio: @unchecked Sendable {
    static let shared = TurnAudio()
    static let seconds = 8
    static let rate = 16_000.0

    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: Int(TurnAudio.rate) * TurnAudio.seconds)
    private var pos = 0
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: TurnAudio.rate, channels: 1, interleaved: false)!

    func reset() {
        lock.lock()
        for i in ring.indices { ring[i] = 0 }
        pos = 0
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard SmartTurn.enabledFlag.value else { return }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * TurnAudio.rate / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let src = out.floatChannelData?[0], out.frameLength > 0 else { return }
        lock.lock()
        for i in 0..<Int(out.frameLength) {
            ring[pos] = src[i]
            pos = (pos + 1) % ring.count
        }
        lock.unlock()
    }

    /// Chronologisch, älteste zuerst (am Anfang Nullen, solange noch keine 8 s gehört wurden).
    func snapshot() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Array(ring[pos...] + ring[..<pos])
    }
}

/// Akustisches Turn-Ende mit Smart Turn v3 (Pipecat, offen, Whisper-Tiny + Klassifikator, 23 Sprachen inkl. Deutsch):
/// Hört an Tonfall und Satzmelodie der letzten 8 Sekunden, ob der Nutzer fertig ist – nicht nur an der Stille.
///
/// Das Modell kommt per `Tools/smartturn/convert.sh` als Core-ML-Modell nach
/// `~/Library/Application Support/OSKAR/SmartTurn/`. Fehlt es, bleibt es bei der Text-Heuristik (SpeechInput.utteranceShape).
/// Beim Laden rechnet OSKAR eine Referenzaufnahme durch und vergleicht mit dem Ergebnis des Original-Modells –
/// passt es nicht, bleibt das Modell aus (lieber kein Signal als ein falsches).
@MainActor
final class SmartTurn {
    static let shared = SmartTurn()

    /// Für den Audio-Thread: Lohnt es sich, den Ringpuffer zu füllen?
    nonisolated static let enabledFlag = AtomicFlag()

    private(set) var available = false
    private(set) var status = "Nicht geladen."
    private var model: MLModel?
    private var inputName = "input_features"
    private var normalize = false
    private var loading = false

    nonisolated static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OSKAR/SmartTurn", isDirectory: true)
    }

    /// Lädt das Modell im Hintergrund (einmal).
    func load() {
        guard !available, !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let result = Self.loadModel()
            await MainActor.run {
                self.loading = false
                switch result {
                case .success(let r):
                    self.model = r.model
                    self.inputName = r.input
                    self.normalize = r.normalize
                    self.available = true
                    self.status = r.note
                    Self.enabledFlag.value = true
                case .failure(let e):
                    self.available = false
                    self.status = e.localizedDescription
                    Self.enabledFlag.value = false
                }
                SpotifyService.log("Smart Turn: \(self.status)")
            }
        }
    }

    /// Wahrscheinlichkeit, dass der Nutzer fertig ist (0…1), oder nil ohne Modell.
    func probability() async -> Float? {
        guard available, let model else { return nil }
        let audio = TurnAudio.shared.snapshot()
        let input = inputName, norm = normalize
        let box = ModelBox(model)
        return await Task.detached(priority: .userInitiated) {
            Self.predict(box.model, input: input, audio: audio, normalize: norm)
        }.value
    }

    // MARK: Laden und Selbsttest

    private struct Loaded { let model: MLModel; let input: String; let normalize: Bool; let note: String }

    nonisolated private static func loadModel() -> Result<Loaded, Error> {
        func fail(_ m: String) -> Result<Loaded, Error> { .failure(NSError(domain: "SmartTurn", code: 1, userInfo: [NSLocalizedDescriptionKey: m])) }
        let fm = FileManager.default
        let dir = folder
        let compiled = dir.appendingPathComponent("SmartTurn.mlmodelc")
        let package = dir.appendingPathComponent("SmartTurn.mlpackage")
        var url = compiled
        if !fm.fileExists(atPath: compiled.path) {
            guard fm.fileExists(atPath: package.path) else { return fail("Kein Modell – Tools/smartturn/convert.sh ausführen (optional).") }
            do {
                let tmp = try MLModel.compileModel(at: package)
                try? fm.removeItem(at: compiled)
                try fm.moveItem(at: tmp, to: compiled)
            } catch { return fail("Modell ließ sich nicht kompilieren: \(error.localizedDescription)") }
            url = compiled
        }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let model = try? MLModel(contentsOf: url, configuration: config) else { return fail("Modell ließ sich nicht laden.") }
        guard let (name, desc) = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.type == .multiArray }),
              let shape = desc.multiArrayConstraint?.shape.map(\.intValue), shape.suffix(2) == [80, 800] else {
            return fail("Unerwartete Modell-Eingabe (erwartet 80×800 Mel-Merkmale).")
        }
        // Selbsttest gegen die Referenz des Original-Modells
        let refAudio = dir.appendingPathComponent("reference.f32")
        let refJSON = dir.appendingPathComponent("reference.json")
        guard let data = try? Data(contentsOf: refAudio),
              let meta = try? JSONSerialization.jsonObject(with: Data(contentsOf: refJSON)) as? [String: Any],
              let expected = (meta["probability"] as? NSNumber)?.floatValue else {
            return fail("Referenz fehlt – Modell bleibt aus (convert.sh erneut ausführen).")
        }
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var audio = [Float](repeating: 0, count: Int(TurnAudio.rate) * TurnAudio.seconds)
        let n = min(samples.count, audio.count)
        audio.replaceSubrange((audio.count - n)..., with: samples.suffix(n))
        var best: (Bool, Float)?
        for norm in [false, true] {
            guard let p = predict(model, input: name, audio: audio, normalize: norm) else { continue }
            let diff = abs(p - expected)
            if best == nil || diff < abs(best!.1 - expected) { best = (norm, p) }
        }
        guard let (norm, p) = best, abs(p - expected) < 0.05 else {
            return fail(String(format: "Selbsttest fehlgeschlagen (erwartet %.3f, berechnet %.3f) – Modell bleibt aus.", expected, best?.1 ?? -1))
        }
        return .success(Loaded(model: model, input: name, normalize: norm,
                               note: String(format: "aktiv (Selbsttest %.3f ≈ %.3f%@)", p, expected, norm ? ", normalisiert" : "")))
    }

    nonisolated private static func predict(_ model: MLModel, input: String, audio: [Float], normalize: Bool) -> Float? {
        let features = WhisperFeatures.logMel(audio, normalize: normalize)   // 80 × 800, zeilenweise
        guard let array = try? MLMultiArray(shape: [1, 80, 800], dataType: .float32) else { return nil }
        let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: features.count)
        features.withUnsafeBufferPointer { ptr.update(from: $0.baseAddress!, count: features.count) }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [input: MLFeatureValue(multiArray: array)]),
              let out = try? model.prediction(from: provider) else { return nil }
        for name in out.featureNames {
            guard let v = out.featureValue(for: name)?.multiArrayValue, v.count > 0 else { continue }
            let x = v[0].floatValue
            // Manche Exporte liefern Logits statt Wahrscheinlichkeit
            return (0...1).contains(x) ? x : 1 / (1 + exp(-x))
        }
        return nil
    }
}

/// Threadsicherer Schalter.
final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}

private final class ModelBox: @unchecked Sendable {
    let model: MLModel
    init(_ m: MLModel) { model = m }
}

/// Log-Mel-Merkmale wie Whisper (WhisperFeatureExtractor): 16 kHz, Fenster 400, Schritt 160, 80 Mel-Bänder (Slaney).
enum WhisperFeatures {
    static let nFFT = 400, hop = 160, mels = 80, bins = 201

    /// Mel-Filterbank 80 × 201 (Slaney-Skala und -Normierung, wie librosa / transformers).
    static let filters: [Float] = {
        func hzToMel(_ f: Double) -> Double {
            let fsp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fsp, step = log(6.4) / 27
            return f < minLogHz ? f / fsp : minLogMel + log(f / minLogHz) / step
        }
        func melToHz(_ m: Double) -> Double {
            let fsp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fsp, step = log(6.4) / 27
            return m < minLogMel ? m * fsp : minLogHz * exp(step * (m - minLogMel))
        }
        let fftFreqs = (0..<bins).map { Double($0) * 8000 / Double(bins - 1) }
        let lo = hzToMel(0), hi = hzToMel(8000)
        let melF = (0..<(mels + 2)).map { melToHz(lo + (hi - lo) * Double($0) / Double(mels + 1)) }
        var w = [Float](repeating: 0, count: mels * bins)
        for i in 0..<mels {
            let enorm = 2 / (melF[i + 2] - melF[i])
            for j in 0..<bins {
                let lower = (fftFreqs[j] - melF[i]) / (melF[i + 1] - melF[i])
                let upper = (melF[i + 2] - fftFreqs[j]) / (melF[i + 2] - melF[i + 1])
                w[i * bins + j] = Float(max(0, min(lower, upper)) * enorm)
            }
        }
        return w
    }()

    /// DFT-Basis (cos/sin) 400 × 201 mit Hann-Fenster (periodisch) eingerechnet – 400 ist keine Zweierpotenz.
    static let basis: (cos: [Float], sin: [Float]) = {
        var c = [Float](repeating: 0, count: nFFT * bins), s = c
        for n in 0..<nFFT {
            let win = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(nFFT))
            for k in 0..<bins {
                let a = 2 * Double.pi * Double(k * n) / Double(nFFT)
                c[n * bins + k] = Float(win * cos(a))
                s[n * bins + k] = Float(-win * sin(a))
            }
        }
        return (c, s)
    }()

    /// 8 s Audio (128 000 Samples) → 80 × 800 Merkmale, zeilenweise (Mel-Band × Zeit).
    static func logMel(_ audioIn: [Float], normalize: Bool) -> [Float] {
        var audio = audioIn
        if normalize {
            var mean: Float = 0, sd: Float = 0
            vDSP_normalize(audio, 1, nil, 1, &mean, &sd, vDSP_Length(audio.count))
            let denom = sqrt(sd * sd + 1e-7)
            audio = audio.map { ($0 - mean) / denom }
        }
        // center=True: an beiden Enden gespiegelt um nFFT/2 auffüllen
        let pad = nFFT / 2
        var padded = [Float](repeating: 0, count: audio.count + 2 * pad)
        for i in 0..<pad {
            padded[pad - 1 - i] = audio[min(audio.count - 1, i + 1)]
            padded[pad + audio.count + i] = audio[max(0, audio.count - 2 - i)]
        }
        padded.replaceSubrange(pad..<(pad + audio.count), with: audio)
        let frames = 800
        // Rahmenmatrix 800 × 400
        var framed = [Float](repeating: 0, count: frames * nFFT)
        for f in 0..<frames {
            let start = f * hop
            framed.replaceSubrange((f * nFFT)..<((f + 1) * nFFT), with: padded[start..<(start + nFFT)])
        }
        // Spektrum: (800 × 400) · (400 × 201)
        var re = [Float](repeating: 0, count: frames * bins), im = re
        vDSP_mmul(framed, 1, basis.cos, 1, &re, 1, vDSP_Length(frames), vDSP_Length(bins), vDSP_Length(nFFT))
        vDSP_mmul(framed, 1, basis.sin, 1, &im, 1, vDSP_Length(frames), vDSP_Length(bins), vDSP_Length(nFFT))
        var power = [Float](repeating: 0, count: frames * bins)
        for i in 0..<power.count { power[i] = re[i] * re[i] + im[i] * im[i] }
        // Mel: (80 × 201) · (201 × 800) – dafür Leistung transponieren
        var powerT = [Float](repeating: 0, count: bins * frames)
        vDSP_mtrans(power, 1, &powerT, 1, vDSP_Length(bins), vDSP_Length(frames))
        var mel = [Float](repeating: 0, count: mels * frames)
        vDSP_mmul(filters, 1, powerT, 1, &mel, 1, vDSP_Length(mels), vDSP_Length(frames), vDSP_Length(bins))
        // log10, auf (Maximum − 8) begrenzen, skalieren
        var maxLog: Float = -.infinity
        for i in 0..<mel.count {
            let v = log10(max(mel[i], 1e-10))
            mel[i] = v
            maxLog = max(maxLog, v)
        }
        for i in 0..<mel.count { mel[i] = (max(mel[i], maxLog - 8) + 4) / 4 }
        return mel
    }
}
