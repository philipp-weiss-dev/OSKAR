import AVFoundation
import NaturalLanguage

/// Wann war zuletzt eine Stimme zu hören? Direkt am Ton gemessen (Audio-Thread) – der erkannte Text kommt
/// bis zu einer Sekunde später und schubweise, taugt also nicht als Uhr für das Satzende.
final class VoiceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var floor: Float = 0.01
    private var peak: Float = 0
    private var smooth: Float = 0
    private var run = 0
    private var voiceAt: Date?
    private var firstAt: Date?
    private var resumedAt: Date?
    private var gaps: [Double] = []

    /// Ende der letzten hörbaren Silbe, nil = noch keine Stimme.
    var lastVoice: Date? { lock.withLock { voiceAt } }

    /// Beginn der ersten Silbe.
    var firstVoice: Date? { lock.withLock { firstAt } }
    /// Seit wann ohne Pause gesprochen wird.
    var resumed: Date? { lock.withLock { resumedAt } }

    /// Pausen zwischen den Silben seit dem letzten Abholen (Sekunden) – daraus lernt OSKAR das Sprechtempo der Person.
    func takeGaps() -> [Double] { lock.withLock { defer { gaps = [] }; return gaps } }

    /// `end`: Zeitpunkt des letzten Werts im Puffer.
    func append(_ buffer: AVAudioPCMBuffer, end: Date = Date()) {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let total = Int(buffer.frameLength), stride = buffer.stride
        // Auch große Puffer (100 ms) in 20-ms-Schritten bewerten, sonst schwankt das Ende um eine Pufferlänge
        let n = max(1, min(total, Int(buffer.format.sampleRate * 0.02)))
        lock.lock(); defer { lock.unlock() }
        var from = 0
        while from < total {
            let to = min(total, from + n)
            var sum: Float = 0
            for i in from..<to { let x = data[i * stride]; sum += x * x }
            let rms = sqrt(sum / Float(to - from))
            smooth = smooth == 0 ? rms : smooth * 0.6 + rms * 0.4
            // Grundrauschen: fällt sofort, steigt langsam (Lüfter, Straße)
            floor = smooth < floor ? max(smooth, 0.0001) : min(0.05, floor * 1.004)
            peak *= 0.998
            // Deutlich über dem Rauschen und nicht viel leiser als die Person selbst (Fernseher nebenan)
            if rms > max(0.0006, floor * 2.8, peak * 0.05) {
                run += 1
                if run >= 2 {   // ein einzelner Knacks ist keine Stimme
                    peak = max(peak, smooth)
                    let at = end.addingTimeInterval(-Double(total - to) / buffer.format.sampleRate)
                    if firstAt == nil { firstAt = at; resumedAt = at }
                    if let last = voiceAt, at.timeIntervalSince(last) > 0.25 { gaps.append(at.timeIntervalSince(last)); resumedAt = at }
                    voiceAt = at
                }
            } else {
                run = 0
            }
            from = to
        }
    }
}

/// Wie lange muss es nach der letzten Silbe still sein, bis jemand fertig ist?
/// Text (Satzbau) und Tonfall (Smart Turn) entscheiden gemeinsam.
enum TurnEnd {
    /// So lange nach der letzten Silbe wird das Gehörte fertig ausgewertet.
    static let flushAfter = 0.3
    /// Zu diesen Zeiten in der Stille wird der Tonfall beurteilt; es zählt das Mittel (einzelne Urteile schwanken stark).
    static let judgeAt = [0.2, 0.4, 0.7, 1.0]

    /// `melody`: Wahrscheinlichkeit aus dem Tonfall (nil ohne Modell). `base`: gewünschte Geduld (1,4 = normal).
    /// `thinking`: übliche Denkpause der Person, falls schon gelernt.
    static func need(_ shape: SpeechInput.UtteranceShape, melody: Float?, base: Double, thinking: Double?) -> Double {
        max(0.42, wait(shape, melody: melody, scale: min(1.5, max(0.6, base / 1.4)), pause: min(1.5, (thinking ?? 0) + 0.15)))
    }

    private static func wait(_ shape: SpeechInput.UtteranceShape, melody: Float?, scale: Double, pause: Double) -> Double {
        guard let p = melody else {
            switch shape {
            case .complete: return 0.7 * scale
            case .open: return max(1.1 * scale, pause)
            case .unsure: return max(1.3 * scale, pause)
            case .incomplete: return 2.4 * scale
            }
        }
        // 0 = klingt nach „geht noch weiter“, 1 = klingt eindeutig fertig
        let done = Double(min(1, max(0, (p - 0.3) / 0.45)))
        func between(_ slow: Double, _ fast: Double) -> Double { (slow + (fast - slow) * done) * scale }
        switch shape {
        case .complete: return between(1.3, 0.5)
        case .open: return done == 1 ? 0.6 * scale : max(between(1.5, 0.6), pause)
        case .unsure: return done == 1 ? 0.65 * scale : max(between(1.8, 0.65), pause)
        case .incomplete: return p > 0.9 ? 1.7 * scale : 2.4 * scale
        }
    }

    /// Nebensatz ohne Verb („…, dass ich heute“, „…, wenn wir am Wochenende“): Im Deutschen steht es am Ende – da kommt noch etwas.
    static func awaitsVerb(_ text: String) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        let openers: Set<String> = ["dass", "weil", "wenn", "ob", "obwohl", "falls", "bevor", "nachdem", "sodass", "sobald", "solange"]
        guard let i = words.lastIndex(where: { openers.contains($0.lowercased()) }), words.count - i <= 12 else { return false }
        let clause = words[(i + 1)...].joined(separator: " ")
        guard !clause.isEmpty else { return true }
        let whole = words.joined(separator: " ")
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = whole
        tagger.setLanguage(.german, range: whole.startIndex..<whole.endIndex)
        let start = whole.index(whole.endIndex, offsetBy: -clause.count)
        var verb = false
        tagger.enumerateTags(in: start..<whole.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, _ in
            if tag == .verb { verb = true }
            return !verb
        }
        return !verb
    }
}
