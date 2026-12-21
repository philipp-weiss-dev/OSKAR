import AVFoundation

/// Echte Atemzüge in der eigenen Stimme: aus der Stimmprobe (10 s bis 5 min) ausgeschnitten – gleiche Stimme, gleicher Raum.
/// Chatterbox Multilingual kann keine Atem-Tags, also holt OSKAR die Atemzüge dort, wo die Stimme herkommt.
/// Gesucht werden leise, rauschige (stimmlose) Stellen von 0,18–0,7 s direkt vor dem Weitersprechen – das Einatmen vor
/// einem Satz. Leise eingesetzt vor längeren Sätzen, etwa alle paar Sekunden Rede, nie mechanisch regelmäßig.
@MainActor
enum Breaths {
    struct Clip {
        let buffer: AVAudioPCMBuffer
        /// Lautheit relativ zur Sprache der Aufnahme (RMS-Verhältnis) – so bleibt das Verhältnis im Einsatz gleich.
        let relative: Float
    }

    private static var cache: [String: [Clip]] = [:]
    private static var preparing = Set<String>()
    private static var last: [String: Int] = [:]
    /// Seit dem letzten Atemzug gesprochene Sekunden (über Antworten hinweg).
    private static var spokenSince: Double = 99

    private static func key(_ v: CloneVoice) -> String {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: v.file.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(v.id)|\(Int(mtime))"
    }

    /// Wie viele Atemzüge in der Stimmprobe gefunden wurden (nil = noch nicht ausgewertet).
    static func count(for v: CloneVoice) -> Int? { cache[key(v)]?.count }

    /// Einmal je Stimme im Hintergrund auswerten.
    static func prepare(_ v: CloneVoice) {
        let k = key(v)
        guard cache[k] == nil, !preparing.contains(k) else { return }
        preparing.insert(k)
        let url = v.file
        Task {
            let found = await Task.detached { extract(from: url) }.value
            cache[k] = found.compactMap { s in
                guard let b = AVAudioPCMBuffer(pcmFormat: SpeechOutput.playFormat, frameCapacity: AVAudioFrameCount(s.samples.count)),
                      let d = b.floatChannelData?[0] else { return nil }
                for (i, x) in s.samples.enumerated() { d[i] = x }
                b.frameLength = AVAudioFrameCount(s.samples.count)
                return Clip(buffer: b, relative: s.relative)
            }
            preparing.remove(k)
            SpotifyService.log("Atem: \(cache[k]?.count ?? 0) Atemzüge in „\(v.name)“ gefunden")
        }
    }

    /// Soll vor diesem Stück geatmet werden? Zählt die Redezeit mit und entscheidet locker: vor längeren Sätzen,
    /// wenn seit dem letzten Atemzug ein paar Sekunden gesprochen wurde – mit etwas Zufall, damit es nie im Takt kommt.
    static func breathBefore(_ text: String, voice v: CloneVoice, firstOfAnswer: Bool) -> Clip? {
        guard Prefs.breaths else { return nil }
        guard let clips = cache[key(v)], !clips.isEmpty else { prepare(v); return nil }
        let long = text.count >= 60
        let due = spokenSince > .random(in: 4.5...8)
        guard long, firstOfAnswer || due, Double.random(in: 0...1) < 0.75 else { return nil }
        var i = Int.random(in: 0..<clips.count)
        if clips.count > 1, i == last[v.id] { i = (i + 1) % clips.count }
        last[v.id] = i
        spokenSince = 0
        return clips[i]
    }

    /// Gesprochene Zeit mitzählen.
    static func spoke(_ seconds: Double) { spokenSince += seconds }

    /// Atemzug + kurze Lücke vor das Stück setzen; Lautheit im selben Verhältnis zur Sprache wie in der Aufnahme
    /// (etwas leiser – OSKAR soll atmen, nicht schnaufen). Liefert den neuen Puffer und wie lang der Vorlauf ist.
    static func prepend(_ clip: Clip, to speech: AVAudioPCMBuffer) -> (AVAudioPCMBuffer, Double)? {
        guard let s = speech.floatChannelData?[0], let b = clip.buffer.floatChannelData?[0],
              speech.format.sampleRate == clip.buffer.format.sampleRate else { return nil }
        let n = Int(speech.frameLength), m = Int(clip.buffer.frameLength)
        let gap = Int(speech.format.sampleRate * 0.07)
        var sum: Float = 0, voiced = 0
        for i in 0..<n where abs(s[i]) > 0.01 { sum += s[i] * s[i]; voiced += 1 }
        let speechRMS = voiced > 0 ? sqrt(sum / Float(voiced)) : 0.1
        var bsum: Float = 0
        for i in 0..<m { bsum += b[i] * b[i] }
        let breathRMS = max(1e-5, sqrt(bsum / Float(max(1, m))))
        let gain = min(4, speechRMS * clip.relative * 0.75 / breathRMS)
        guard let out = AVAudioPCMBuffer(pcmFormat: speech.format, frameCapacity: AVAudioFrameCount(m + gap + n)),
              let d = out.floatChannelData?[0] else { return nil }
        for i in 0..<m { d[i] = b[i] * gain }
        for i in m..<(m + gap) { d[i] = 0 }
        for i in 0..<n { d[m + gap + i] = s[i] }
        out.frameLength = AVAudioFrameCount(m + gap + n)
        return (out, Double(m + gap) / speech.format.sampleRate)
    }

    // MARK: - Suche in der Aufnahme

    struct Found: Sendable {
        let samples: [Float]
        let relative: Float
    }

    /// Atemzüge finden: 10-ms-Fenster nach Lautheit und Nulldurchgängen. Atem ist leise (deutlich unter der Sprache,
    /// aber über dem Grundrauschen) und rauschig (viele Nulldurchgänge, keine Tonhöhe) und endet kurz vor Sprache.
    nonisolated static func extract(from url: URL) -> [Found] {
        guard let file = try? AVAudioFile(forReading: url),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false),
              let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: src)) != nil else { return [] }
        var samples: [Float]
        if file.processingFormat.sampleRate == 24_000, file.processingFormat.channelCount == 1, let p = src.floatChannelData?[0] {
            samples = Array(UnsafeBufferPointer(start: p, count: Int(src.frameLength)))
        } else if let conv = SpeechOutput.convertNonisolated(src, to: mono), let p = conv.floatChannelData?[0] {
            samples = Array(UnsafeBufferPointer(start: p, count: Int(conv.frameLength)))
        } else { return [] }
        let rate = 24_000, f = rate / 100
        let frames = samples.count / f
        guard frames > 100 else { return [] }
        var rms = [Float](repeating: 0, count: frames), zcr = [Float](repeating: 0, count: frames)
        for j in 0..<frames {
            var e: Float = 0, z = 0
            let base = j * f
            for k in 0..<f {
                let x = samples[base + k]
                e += x * x
                if k > 0, (x >= 0) != (samples[base + k - 1] >= 0) { z += 1 }
            }
            rms[j] = sqrt(e / Float(f))
            zcr[j] = Float(z) / Float(f)
        }
        let sorted = rms.sorted()
        let floor = sorted[frames / 10], p95 = sorted[frames * 95 / 100]
        guard p95 > 0.005 else { return [] }
        let speechLevel = p95 * 0.18
        // Sprachpegel (Mittel der deutlich lauten Fenster) als Bezug für die Lautheit der Atemzüge
        let loud = rms.filter { $0 > speechLevel }
        let speechRMS = loud.isEmpty ? p95 : loud.reduce(0, +) / Float(loud.count)
        func isBreath(_ j: Int) -> Bool {
            rms[j] > max(floor * 2.2, p95 * 0.012) && rms[j] < speechLevel && zcr[j] > 0.09
        }
        var out: [Found] = []
        var j = 0
        while j < frames {
            guard isBreath(j) else { j += 1; continue }
            var e = j
            while e + 1 < frames, isBreath(e + 1) || (e + 2 < frames && isBreath(e + 2) && rms[e + 1] < speechLevel) { e += 1 }
            let len = e - j + 1
            // 0,18–0,7 s lang, davor keine Sprache (≥ 80 ms), danach Sprache innerhalb von 0,35 s
            let before = (max(0, j - 8)..<j).allSatisfy { rms[$0] < speechLevel }
            let after = ((e + 1)..<min(frames, e + 36)).contains { rms[$0] > speechLevel }
            if (18...70).contains(len), before, after {
                let a = max(0, (j - 3) * f), b = min(samples.count, (e + 3) * f)
                var clip = Array(samples[a..<b])
                let fade = min(clip.count / 3, rate / 40)
                for k in 0..<fade {
                    let g = Float(k) / Float(fade)
                    clip[k] *= g
                    clip[clip.count - 1 - k] *= g
                }
                var s: Float = 0
                for x in clip { s += x * x }
                let r = sqrt(s / Float(clip.count)) / speechRMS
                out.append(Found(samples: clip, relative: min(0.3, max(0.04, r))))
            }
            j = e + 1
        }
        // Die deutlichsten (aber nicht lautesten) behalten – zu laute Stellen sind oft Geräusche
        out.sort { abs($0.relative - 0.12) < abs($1.relative - 0.12) }
        return Array(out.prefix(12))
    }
}
