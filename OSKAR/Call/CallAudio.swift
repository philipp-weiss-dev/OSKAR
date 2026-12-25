#if os(macOS)
import AVFoundation
import CoreAudio

// Ton fürs Telefonat. Der Anruf läuft über die Telefon-App (iPhone in der Nähe):
//   Gegenseite → Lautsprecher, mitgehört über einen Process Tap (`CallEar`)
//   OSKAR → virtuelles Gerät (`CallMouth`), dessen Eingang während des Anrufs das Standard-Mikrofon ist.
// So hört die Gegenseite nur OSKAR, nicht den Raum, und OSKAR hört sich nicht selbst.

struct CallError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// Core-Audio-Geräte: virtuelles Kabel finden, Standard-Mikrofon umstellen, sehen, wer gerade aufnimmt.
enum CallDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let restoreKey = "callPreviousInput"

    /// Virtuelles Gerät, das Ton von seinem Ausgang an seinen Eingang weitergibt (BlackHole …).
    /// Nicht am Namen erkannt, sondern ausprobiert: kurzer Ton hinein, kommt er wieder heraus?
    /// `asMicrophone`: muss als Standard-Mikrofon taugen, nur so spricht es in die Telefon-App. Manche Geräte (Microsoft Teams Audio)
    /// verbieten das; macOS ignoriert die Umstellung dann, ohne einen Fehler zu melden.
    static func loopback(asMicrophone: Bool = true) async -> AudioDeviceID? {
        await Task.detached(priority: .userInitiated) {
            let virtual = list(system, kAudioHardwarePropertyDevices).filter {
                value($0, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeVirtual
                    && (!asMicrophone || value($0, kAudioDevicePropertyDeviceCanBeDefaultDevice, UInt32(0), scope: kAudioObjectPropertyScopeInput) == 1)
            }
            // BlackHole ist genau dafür gemacht → zuerst
            return virtual.sorted { a, _ in name(a).localizedCaseInsensitiveContains("blackhole") }
                .first { value($0, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) == 0 && echoes($0) }
        }.value
    }

    private final class Probe: @unchecked Sendable { var phase = 0.0; var peak: Float = 0 }

    private static func echoes(_ id: AudioDeviceID) -> Bool {
        let probe = Probe()
        var proc: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&proc, id, nil, { _, input, _, output, _ in
            for b in UnsafeMutableAudioBufferListPointer(output) {
                guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let ch = Int(max(1, b.mNumberChannels))
                for i in 0..<(Int(b.mDataByteSize) / 4 / ch) {
                    let v = Float(sin(probe.phase)) * 0.05
                    probe.phase += 2 * .pi * 440 / 48_000
                    for c in 0..<ch { p[i * ch + c] = v }
                }
            }
            for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for i in 0..<(Int(b.mDataByteSize) / 4) { probe.peak = max(probe.peak, abs(p[i])) }
            }
        }) == noErr, let proc else { return false }
        defer { AudioDeviceStop(id, proc); AudioDeviceDestroyIOProcID(id, proc) }
        guard AudioDeviceStart(id, proc) == noErr else { return false }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.05)
            if probe.peak > 0.01 { return true }
        }
        return false
    }

    /// Standard-Mikrofon aufs virtuelle Gerät. Das bisherige wird gemerkt – auch über einen Absturz hinweg.
    static func routeInput(to id: AudioDeviceID) async throws {
        let old = value(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
        if old != id { UserDefaults.standard.set(string(old, kAudioDevicePropertyDeviceUID), forKey: restoreKey) }
        // Der Rückgabewert allein beweist nichts, also nachsehen
        if setDefaultInput(id) {
            for _ in 0..<10 {
                if value(system, kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0)) == id { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        restoreInput()
        throw CallError("Das Mikrofon ließ sich nicht auf OSKAR umstellen. Ich habe nicht angerufen.")
    }

    /// Eigenes Mikrofon zurück. Auch beim Start der App aufrufen (nach einem Absturz mitten im Anruf).
    static func restoreInput() {
        guard let uid = UserDefaults.standard.string(forKey: restoreKey) else { return }
        let hit = list(system, kAudioHardwarePropertyDevices).first { string($0, kAudioDevicePropertyDeviceUID) == uid }
        if let hit, !setDefaultInput(hit) { return }
        UserDefaults.standard.removeObject(forKey: restoreKey)
    }

    private static func setDefaultInput(_ id: AudioDeviceID) -> Bool {
        var a = address(kAudioHardwarePropertyDefaultInputDevice), dev = id
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &dev) == noErr
    }

    /// Fremde Programme, die gerade ein Mikrofon benutzen – so ist zu sehen, ob ein Anruf läuft.
    static func recordingProcesses() -> Set<pid_t> {
        let own = ProcessInfo.processInfo.processIdentifier
        return Set(list(system, kAudioHardwarePropertyProcessObjectList).compactMap { p in
            guard value(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0 else { return nil }
            let pid = value(p, kAudioProcessPropertyPID, pid_t(0))
            // Siri und die Mikrofon-Anzeige hören ständig mit
            let id = string(p, kAudioProcessPropertyBundleID).lowercased()
            return pid == own || id.contains("speech") || id.contains("siri") || id.contains("controlcenter") ? nil : pid
        })
    }

    static func processObject(_ pid: pid_t) -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = pid
        var out = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &out) == noErr,
              out != kAudioObjectUnknown else { return nil }
        return out
    }

    static func processObjects(bundles: Set<String>) -> [AudioObjectID] {
        list(system, kAudioHardwarePropertyProcessObjectList).filter { bundles.contains(string($0, kAudioProcessPropertyBundleID)) }
    }

    static var defaultOutputUID: String {
        string(value(system, kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)), kAudioDevicePropertyDeviceUID)
    }

    static func name(_ id: AudioObjectID) -> String { string(id, kAudioObjectPropertyName) }

    // MARK: Eigenschaften lesen

    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ fallback: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T {
        var a = address(s), v = fallback, size = UInt32(MemoryLayout<T>.size)
        a.mScope = scope
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : fallback
    }

    private static func string(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
        var a = address(s), v: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr, let v else { return "" }
        return v.takeRetainedValue() as String
    }

    private static func list(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(s), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}

/// Hört, was aus den Lautsprechern kommt (ohne OSKAR und Musik-Apps) – während des Anrufs also die Gegenseite.
/// Nichts wird gespeichert; die Puffer gehen direkt in die Spracherkennung auf dem Gerät.
final class CallEar: @unchecked Sendable {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "oskar.call.ear", qos: .userInteractive)

    /// `only`: genau diese Prozesse hören (für die Probe) statt aller außer OSKAR und Musik.
    func start(only: [AudioObjectID]? = nil, onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let own = CallDevices.processObject(ProcessInfo.processInfo.processIdentifier).map { [$0] } ?? []
        let desc = only.map { CATapDescription(monoMixdownOfProcesses: $0) }
            ?? CATapDescription(monoGlobalTapButExcludeProcesses: own + CallDevices.processObjects(bundles: ["com.spotify.client", "com.apple.Music"]))
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { throw CallError("OSKAR darf den Ton des Macs nicht mithören. " + Self.permissionHint) }
        var stream = CallDevices.value(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
        guard let format = AVAudioFormat(streamDescription: &stream) else { stop(); throw CallError("Der Ton des Macs hat ein unbekanntes Format.") }
        let output = CallDevices.defaultOutputUID
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OSKAR Anruf",
            kAudioAggregateDeviceUIDKey: "de.oskar.call." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &device) == noErr else { stop(); throw CallError("Mithören ließ sich nicht einrichten.") }
        let ok = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
            // Hat das Ausgabegerät selbst ein Mikrofon, kommt dessen Ton zuerst – der Tap ist immer der letzte Puffer
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let last = buffers.last, let src = last.mData, last.mDataByteSize > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: last.mDataByteSize / max(1, format.streamDescription.pointee.mBytesPerFrame)),
                  let dst = copy.mutableAudioBufferList.pointee.mBuffers.mData else { return }
            copy.frameLength = copy.frameCapacity
            memcpy(dst, src, Int(min(last.mDataByteSize, copy.mutableAudioBufferList.pointee.mBuffers.mDataByteSize)))
            onBuffer(copy)
        }
        guard ok == noErr, let proc, AudioDeviceStart(device, proc) == noErr else { stop(); throw CallError("Mithören ließ sich nicht starten.") }
    }

    func stop() {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        device = AudioObjectID(kAudioObjectUnknown); tap = AudioObjectID(kAudioObjectUnknown)
    }

    static let permissionHint = "Bitte in Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme OSKAR erlauben und es dann noch einmal sagen."
}

/// Was am Ohr ankommt: wann zuletzt gesprochen wurde (Pausen erkennen) und ob überhaupt Ton kommt.
final class CallHearing: @unchecked Sendable {
    private let lock = NSLock()
    private var floor: Float = 0.004
    private var voiceAt = Date.distantPast
    private var top: Float = 0

    /// Zuletzt Stimme (oder anderes Lautes) gehört.
    var lastVoice: Date { lock.lock(); defer { lock.unlock() }; return voiceAt }
    /// Lautester Wert bisher – 0 heißt: macOS liefert nur Stille (Erlaubnis fehlt).
    var peak: Float { lock.lock(); defer { lock.unlock() }; return top }

    func add(_ b: AVAudioPCMBuffer) {
        guard let p = b.floatChannelData?[0], b.frameLength > 0 else { return }
        let n = Int(b.frameLength) * (b.format.isInterleaved ? Int(b.format.channelCount) : 1)
        var sum: Float = 0, m: Float = 0
        for i in 0..<n { sum += p[i] * p[i]; m = max(m, abs(p[i])) }
        let rms = sqrt(sum / Float(n))
        lock.lock()
        top = max(top, m)
        // Grundrauschen: fällt sofort, steigt langsam
        floor = rms < floor ? max(rms, 0.0005) : min(0.02, floor * 1.003)
        if rms > max(0.006, floor * 3) { voiceAt = Date() }
        lock.unlock()
        TurnAudio.shared.append(b)
    }
}

/// OSKARs Stimme in den Anruf – und leiser auf die Lautsprecher, damit man beide Seiten hört.
@MainActor
final class CallMouth {
    private let line = AVAudioEngine(), room = AVAudioEngine()
    private let linePlayer = AVAudioPlayerNode(), roomPlayer = AVAudioPlayerNode()

    func start(on device: AudioDeviceID) throws {
        var dev = device
        guard let unit = line.outputNode.audioUnit,
              AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                                   UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { throw CallError("Das virtuelle Mikrofon ließ sich nicht öffnen.") }
        for (engine, player) in [(line, linePlayer), (room, roomPlayer)] {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: SpeechOutput.playFormat)
            engine.prepare()
            try engine.start()
            player.play()
        }
        room.mainMixerNode.outputVolume = 0.5
    }

    /// Spielt ab und wartet bis zum Ende (oder bis `hush`).
    func play(_ buf: AVAudioPCMBuffer) async {
        let seconds = Double(buf.frameLength) / buf.format.sampleRate
        if room.isRunning { roomPlayer.scheduleBuffer(buf, completionHandler: nil) }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            linePlayer.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in if once.claim() { c.resume() } }
            // Bleibt die Engine stehen (Gerät weg), nicht ewig warten
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { if once.claim() { c.resume() } }
        }
    }

    /// Sofort still (ins Wort gefallen).
    func hush() {
        for p in [linePlayer, roomPlayer] where p.engine?.isRunning == true { p.stop(); p.play() }
    }

    func stop() {
        for p in [linePlayer, roomPlayer] where p.engine != nil { p.stop() }
        line.stop(); room.stop()
    }

    /// Darf OSKAR den Ton des Macs mithören? macOS meldet ein Nein nicht, es liefert nur Stille. Darum die Probe:
    /// einen kaum hörbaren Ton spielen und nachsehen, ob er ankommt. Beim ersten Mal fragt macOS dabei nach der Erlaubnis.
    static func canHear() async -> Bool {
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: SpeechOutput.playFormat)
        guard (try? engine.start()) != nil, let own = CallDevices.processObject(ProcessInfo.processInfo.processIdentifier),
              let tone = CallTones.tone([440], seconds: 1.2, level: 0.002) else { return false }
        defer { player.stop(); engine.stop() }
        let ear = CallEar(), hearing = CallHearing()
        do { try ear.start(only: [own]) { hearing.add($0) } } catch { return false }
        defer { ear.stop() }
        player.play()
        player.scheduleBuffer(tone, completionHandler: nil)
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(100))
            if hearing.peak > 0 { return true }
        }
        return false
    }
}

/// Tastentöne fürs Telefonmenü („Drücken Sie die 1“).
enum CallTones {
    private static let rows: [Character: (Double, Double)] = [
        "1": (697, 1209), "2": (697, 1336), "3": (697, 1477), "4": (770, 1209), "5": (770, 1336), "6": (770, 1477),
        "7": (852, 1209), "8": (852, 1336), "9": (852, 1477), "*": (941, 1209), "0": (941, 1336), "#": (941, 1477),
    ]

    static func keys(_ s: String) -> [AVAudioPCMBuffer] {
        s.compactMap { rows[$0] }.compactMap { tone([$0.0, $0.1], seconds: 0.25, level: 0.25, gap: 0.12) }
    }

    static func tone(_ freqs: [Double], seconds: Double, level: Float, gap: Double = 0) -> AVAudioPCMBuffer? {
        let format = SpeechOutput.playFormat, rate = format.sampleRate
        let n = Int(seconds * rate), total = n + Int(gap * rate)
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)), let p = b.floatChannelData?[0] else { return nil }
        b.frameLength = AVAudioFrameCount(total)
        for i in 0..<total { p[i] = i < n ? freqs.reduce(Float(0)) { $0 + Float(sin(2 * .pi * $1 * Double(i) / rate)) } * level : 0 }
        return b
    }
}
#endif
