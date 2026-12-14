#if os(macOS)
import AVFoundation
import CoreAudio
import os

/// Wiedergabe-Puffer für Harus Frames (48 kHz mono) mit kleinem Vorlauf.
///
/// Der Server schickt Frame k+1 erst, wenn unser Nutzer-Frame k komplett ist – das Timing liegt also bei uns:
/// vor dem ersten Frame (und nach jedem Aussetzer) läuft `lead` Stille, damit der nächste Frame lückenlos
/// anschließt. Hängt die Wiedergabe weit hinterher, wird der Überhang mit kurzer Überblendung verworfen.
final class HaruPlayback: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var ring: [Float]
    private var readIndex = 0
    private var count = 0
    /// Stille, die noch vor den echten Samples kommt.
    private var padding = 0
    private var active = false
    private var lead = 9600
    /// Ab so viel Überhang (über `lead`) wird aufgeholt.
    private var tolerance = 4800
    private var levelValue: Float = 0
    private(set) var underruns = 0
    private(set) var dropped = 0

    init(capacity: Int = 48_000 * 8) { ring = [Float](repeating: 0, count: capacity) }

    /// RMS der zuletzt ausgegebenen Samples (0…1).
    var level: Float { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return levelValue }

    /// Neues Gespräch: Puffer leeren, Vorlauf setzen.
    func reset(lead: Int, tolerance: Int) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        readIndex = 0; count = 0; padding = 0; active = false
        self.lead = max(0, lead); self.tolerance = max(960, tolerance)
        underruns = 0; dropped = 0; levelValue = 0
    }

    func push(_ pcm: [Float]) {
        guard !pcm.isEmpty else { return }
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        if !active {
            // Erster Frame oder nach Aussetzer: Vorlauf als Stille, dann spielen
            active = true
            padding = lead
        } else if count + padding > lead + tolerance {
            catchUp(to: lead)
        }
        let cap = ring.count
        // Überlauf (sollte nie passieren): Älteste Samples überschreiben
        if count + pcm.count > cap { let over = count + pcm.count - cap; readIndex = (readIndex + over) % cap; count -= over; dropped += over }
        var w = (readIndex + count) % cap
        for s in pcm { ring[w] = s; w += 1; if w == cap { w = 0 } }
        count += pcm.count
    }

    /// Wirft den ältesten Überhang weg (5 ms Überblendung an der Schnittstelle), bis nur noch `target` wartet.
    private func catchUp(to target: Int) {
        if padding > 0 { let cut = min(padding, count + padding - target); padding -= cut }
        let excess = count + padding - target
        guard excess > 0, count > excess else { return }
        let cap = ring.count
        let fade = min(240, count - excess)
        // Überblenden: das Ende des Verworfenen in den Anfang des Behaltenen
        for i in 0..<fade {
            let a = ring[(readIndex + i) % cap]
            let bIdx = (readIndex + excess + i) % cap
            let t = Float(i) / Float(fade)
            ring[bIdx] = a * (1 - t) + ring[bIdx] * t
        }
        readIndex = (readIndex + excess) % cap
        count -= excess
        dropped += excess
    }

    /// Echtzeit-Thread: `n` Samples liefern, fehlende als Stille.
    func render(_ out: UnsafeMutablePointer<Float>, _ n: Int) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        var i = 0
        if padding > 0 {
            let p = min(padding, n)
            for k in 0..<p { out[k] = 0 }
            padding -= p
            i = p
        }
        let cap = ring.count
        var sum: Float = 0
        while i < n && count > 0 {
            let s = ring[readIndex]
            out[i] = s
            sum += s * s
            readIndex += 1; if readIndex == cap { readIndex = 0 }
            count -= 1
            i += 1
        }
        if i < n {
            if active && count == 0 && padding == 0 {
                // Aussetzer: Der nächste Frame bekommt wieder den vollen Vorlauf
                active = false
                underruns += 1
            }
            for k in i..<n { out[k] = 0 }
        }
        let rms = n > 0 ? sqrt(sum / Float(n)) : 0
        levelValue = max(rms, levelValue * 0.85)
    }
}

/// Mikrofon und Lautsprecher für Haru – mit Echounterdrückung (Voice Processing),
/// damit Haru sich über die Mac-Lautsprecher nicht selbst hört.
///
/// Normalfall: eine AVAudioEngine für beides (die Echounterdrückung braucht Ein- und Ausgabe in derselben VPIO-Einheit).
/// Bluetooth-Eingang: zwei Engines. Auf macOS teilen sich inputNode und outputNode einer Engine eine AUHAL-Einheit –
/// stellte MicChoice dort aufs eingebaute (reine Eingabe-)Mikrofon um, liefe Harus Stimme ins Leere. Deshalb hört eine
/// eigene Aufnahme-Engine übers Mac-Mikrofon, und die Wiedergabe-Engine fasst ihren inputNode nie an – sie bleibt
/// auf dem Standardausgang (den Kopfhörern).
final class HaruAudio: @unchecked Sendable {
    static let sampleRate: Double = 48_000

    let playback = HaruPlayback()
    /// Wiedergabe – und im Normalfall auch das Mikrofon.
    private let engine = AVAudioEngine()
    /// Nur bei Bluetooth-Eingang: eigene Engine fürs Mikrofon.
    private var captureEngine: AVAudioEngine?
    /// Die Engine, an deren inputNode der Tap hängt.
    private var inputEngine: AVAudioEngine { captureEngine ?? engine }
    private var source: AVAudioSourceNode?
    private var converter: AVAudioConverter?
    private let mono48 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: HaruAudio.sampleRate, channels: 1, interleaved: false)!
    private var lock = os_unfair_lock()
    private var chunkSeconds: Double = 0
    private var micHandler: ((_ samples: [Float], _ buffer: AVAudioPCMBuffer) -> Void)?
    private var configObservers: [NSObjectProtocol] = []

    /// Audio-Thread: Mikrofon als 48-kHz-mono-Float (Samples und derselbe Puffer für die Spracherkennung).
    /// Hinter dem Lock – der Tap-Thread liest, der Hauptthread setzt (u. a. beim Stoppen).
    var onMic: ((_ samples: [Float], _ buffer: AVAudioPCMBuffer) -> Void)? {
        get { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return micHandler }
        set { os_unfair_lock_lock(&lock); micHandler = newValue; os_unfair_lock_unlock(&lock) }
    }
    /// Hauptthread: Audiogerät gewechselt, Engine ließ sich nicht wieder starten.
    var onFailure: ((String) -> Void)?
    private(set) var voiceProcessing = false

    /// Größter bisher gesehener Mikrofon-Block (Sekunden) – bestimmt mit, wie spät ein Nutzer-Frame vollständig ist.
    var micChunkSeconds: Double { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return chunkSeconds }

    func start() throws {
        let input: AVAudioInputNode
        // Bluetooth-Kopfhörer als Eingang: kein Echo möglich, dafür übers Mac-Mikrofon hören (sonst Headset-Modus) –
        // in einer eigenen Engine, damit die Ausgabe auf den Kopfhörern bleibt.
        // Sonst Voice Processing an – Echounterdrückung für Lautsprecher.
        if Self.defaultInputIsBluetooth() {
            let capture = AVAudioEngine()
            captureEngine = capture
            input = capture.inputNode
            MicChoice.apply(to: input.audioUnit)
            voiceProcessing = false
        } else {
            input = engine.inputNode
            do {
                try input.setVoiceProcessingEnabled(true)
                voiceProcessing = true
                // Andere Apps nicht vom System ducken lassen – Musik regelt MusicDucker wie im klassischen Modus
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                voiceProcessing = false
                Task { @MainActor in SpotifyService.log("Haru: Echounterdrückung nicht verfügbar (\(error.localizedDescription)) – Kopfhörer empfohlen.") }
            }
        }

        let playback = playback
        let src = AVAudioSourceNode(format: mono48) { _, _, frames, abl -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(abl)
            guard let first = list.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            playback.render(data, Int(frames))
            // Weitere Kanäle (falls der Mixer Stereo verlangt) mit demselben Signal füllen
            for k in 1..<list.count {
                if let d = list[k].mData?.assumingMemoryBound(to: Float.self) { d.update(from: data, count: Int(frames)) }
            }
            return noErr
        }
        engine.attach(src)
        engine.connect(src, to: engine.mainMixerNode, format: mono48)
        source = src

        try installTap(on: input)
        for e in [engine, captureEngine].compactMap({ $0 }) {
            let isInput = e === inputEngine
            let separateCapture = captureEngine != nil && isInput
            configObservers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [weak self, weak e] _ in
                guard let self, let e else { return }
                MainActor.assumeIsolated {
                    SpotifyService.log("Haru: Audiogerät geändert – Engine startet neu.")
                    do {
                        if isInput {
                            // Eigene Aufnahme-Engine: Mikrofonwahl erneut anwenden (das Gerät kann gewechselt haben)
                            if separateCapture { MicChoice.apply(to: e.inputNode.audioUnit) }
                            // Format kann sich geändert haben – Tap neu, sonst scheitert der Start an der Formatprüfung
                            try self.installTap(on: e.inputNode)
                        }
                        try e.start()
                    } catch {
                        self.onFailure?("Audiogerät gewechselt: \(error.localizedDescription)")
                    }
                }
            })
        }
        if let captureEngine {
            captureEngine.prepare()
            try captureEngine.start()
        }
        engine.prepare()
        try engine.start()
    }

    private func installTap(on input: AVAudioInputNode) throws {
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw HaruError("Kein Mikrofon gefunden.")
        }
        input.removeTap(onBus: 0)
        // Kleine Blöcke: Ein Nutzer-Frame ist früher komplett, Haru antwortet schneller
        input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buffer, _ in
            self?.handleMic(buffer)
        }
    }

    func stop() {
        for o in configObservers { NotificationCenter.default.removeObserver(o) }
        configObservers = []
        // Erst den Tap lösen, dann den Handler unter dem Lock leeren (ein laufender Tap-Block liest ihn ebenfalls nur unter dem Lock)
        inputEngine.inputNode.removeTap(onBus: 0)
        onMic = nil
        if let captureEngine, captureEngine.isRunning { captureEngine.stop() }
        if engine.isRunning { engine.stop() }
        if let source { engine.detach(source) }
        source = nil
        // Nur im Normalfall hängt das Mikrofon an `engine` – bei Bluetooth deren inputNode nicht anfassen
        if voiceProcessing { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        voiceProcessing = false
        captureEngine = nil
    }

    /// Tap-Thread: Kanal 0 nehmen, auf 48 kHz bringen, weiterreichen.
    private func handleMic(_ buffer: AVAudioPCMBuffer) {
        let n = Int(buffer.frameLength)
        guard n > 0, let ch = buffer.floatChannelData?[0] else { return }
        let rate = buffer.format.sampleRate
        os_unfair_lock_lock(&lock)
        chunkSeconds = max(chunkSeconds, Double(n) / rate)
        os_unfair_lock_unlock(&lock)
        guard let mono = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!,
                                          frameCapacity: AVAudioFrameCount(n)) else { return }
        mono.frameLength = AVAudioFrameCount(n)
        mono.floatChannelData![0].update(from: ch, count: n)
        var out = mono
        if rate != Self.sampleRate {
            if converter == nil || converter?.inputFormat.sampleRate != rate {
                converter = AVAudioConverter(from: mono.format, to: mono48)
            }
            guard let converter,
                  let converted = AVAudioPCMBuffer(pcmFormat: mono48, frameCapacity: AVAudioFrameCount(Double(n) * Self.sampleRate / rate) + 32)
            else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: converted, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return mono
            }
            guard error == nil, converted.frameLength > 0 else { return }
            out = converted
        }
        let samples = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        // Handler unter dem Lock kopieren, außerhalb aufrufen
        let handler = onMic
        handler?(samples, out)
    }

    /// Ist der Standard-Eingang ein Bluetooth-Gerät (AirPods & Co.)?
    static func defaultInputIsBluetooth() -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr, dev != 0 else { return false }
        addr.mSelector = kAudioDevicePropertyTransportType
        var t: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &t) == noErr else { return false }
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }
}
#endif
