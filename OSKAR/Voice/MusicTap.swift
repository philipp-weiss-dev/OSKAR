#if os(macOS)
import CoreAudio
import Foundation

/// Kleine Helfer für Core-Audio-Eigenschaften.
enum AudioProperty {
    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func value<T>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ start: T) -> T? {
        var a = address(s, scope), v = start, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) } == noErr ? v : nil
    }
    static func ids(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(s, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
    static func string(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), size = UInt32(MemoryLayout<CFString?>.size)
        var v: Unmanaged<CFString>?
        guard withUnsafeMutablePointer(to: &v, { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }
    static var defaultOutput: AudioObjectID? {
        value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0))
            .flatMap { $0 == 0 ? nil : $0 }
    }
}

/// Greift den Ton von Spotify und Apple Music ab, bevor er zum Lautsprecher oder Kopfhörer geht – ohne Mikrofon, ohne
/// OSKARs eigene Stimme und ohne die Musik zu verändern. macOS fragt beim ersten Start um Erlaubnis; ohne sie kommt nur Stille.
@available(macOS 26.0, *)
final class MusicTap {
    static let players = ["com.spotify.client", "com.apple.Music"]

    enum Failure: LocalizedError {
        case step(String, OSStatus)
        var errorDescription: String? { if case .step(let s, let c) = self { "\(s) (\(c))" } else { nil } }
    }

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "OSKAR.MusicTap", qos: .userInitiated)
    private(set) var rate: Double = 0

    /// Spielt gerade einer der Player? Braucht keine Erlaubnis.
    static var playerIsRunning: Bool {
        AudioProperty.ids(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).contains { p in
            guard let b = AudioProperty.string(p, kAudioProcessPropertyBundleID), players.contains(b) else { return false }
            return AudioProperty.value(p, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) == 1
        }
    }

    /// Wie lange der Ton nach dem Abgreifen noch bis zum Ohr braucht, soweit das Gerät es verrät.
    static var outputDelay: Double {
        guard let d = AudioProperty.defaultOutput else { return 0 }
        let out = kAudioObjectPropertyScopeOutput
        let rate = AudioProperty.value(d, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Double(0)) ?? 0
        guard rate > 0 else { return 0 }
        var frames = UInt32(0)
        for s in [kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyBufferFrameSize] {
            frames += AudioProperty.value(d, s, out, UInt32(0)) ?? 0
        }
        if let stream = AudioProperty.ids(d, kAudioDevicePropertyStreams, out).first {
            frames += AudioProperty.value(stream, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
        }
        return min(1, Double(frames) / rate)
    }

    /// Abgriff und privates Hilfsgerät anlegen (hört noch nicht zu). Bewusst ohne Ausgabegerät darin:
    /// Mit Bluetooth-Kopfhörern käme der Ton sonst selbst verspätet hier an.
    func prepare() throws {
        let d = CATapDescription(monoMixdownOfProcesses: [])
        d.name = "OSKAR – Tanz"
        d.bundleIDs = Self.players
        d.isProcessRestoreEnabled = true
        d.isPrivate = true
        d.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(d, &tap), "Ton-Abgriff")
        guard let f = AudioProperty.value(tap, kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal, AudioStreamBasicDescription()),
              f.mSampleRate > 0, f.mFormatFlags & kAudioFormatFlagIsFloat != 0, f.mBitsPerChannel == 32 else {
            stop(); throw Failure.step("Tonformat", 0)
        }
        rate = f.mSampleRate
        let spec: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OSKAR – Tanz",
            kAudioAggregateDeviceUIDKey: "de.oskar.assistant.dance." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        try check(AudioHardwareCreateAggregateDevice(spec as CFDictionary, &device), "Hilfsgerät")
        // Kleine Pakete (gut 5 ms), damit jeder Schlag sofort ankommt. Klappt das nicht, geht es mit der Vorgabe weiter.
        var frames = UInt32(256), a = AudioProperty.address(kAudioDevicePropertyBufferFrameSize)
        AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
    }

    /// Zuhören. `onSound` kommt auf einem eigenen Thread: Mono-Werte und wann der letzte davon gespielt wird.
    func start(_ onSound: @escaping @Sendable (UnsafeBufferPointer<Float>, Double) -> Void) throws {
        let rate = self.rate
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { now, input, time, _, _ in
            let b = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = b.first, let data = first.mData, first.mNumberChannels > 0 else { return }
            let channels = Int(first.mNumberChannels)
            let raw = data.assumingMemoryBound(to: Float.self)
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            guard frames > 0 else { return }
            let host = time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : now.pointee.mHostTime
            let age = (Double(AudioConvertHostTimeToNanos(AudioGetCurrentHostTime())) - Double(AudioConvertHostTimeToNanos(host))) / 1e9
            let end = Date.timeIntervalSinceReferenceDate - age + Double(frames) / rate
            if channels == 1 {
                onSound(UnsafeBufferPointer(start: raw, count: frames), end)
            } else {
                // Das Format ist als Mono bestellt; falls doch mehr Kanäle kommen, den ersten nehmen
                let mono = (0..<frames).map { raw[$0 * channels] }
                mono.withUnsafeBufferPointer { onSound($0, end) }
            }
        }
        try check(status, "Zuhören")
        try check(AudioDeviceStart(device, proc), "Start")
    }

    func stop() {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device); device = AudioObjectID(kAudioObjectUnknown) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = AudioObjectID(kAudioObjectUnknown) }
    }

    deinit { stop() }

    private func check(_ s: OSStatus, _ what: String) throws {
        guard s != noErr else { return }
        stop()
        throw Failure.step(what, s)
    }
}
#endif
