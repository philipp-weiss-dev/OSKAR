#if os(macOS)
import AVFoundation
import AudioToolbox
import CoreAudio
import AppKit
import IOKit.pwr_mgt

/// Spielt den Weckton in Schleife und hebt dafür, wenn nötig, die Lautstärke des Geräts an – nur solange es klingelt.
///
/// Alles läuft auf einer eigenen Warteschlange: Core Audio kann beim Verbinden von Bluetooth-Geräten sekundenlang hängen,
/// das darf den Hauptthread nicht treffen.
final class MacRingAudio: @unchecked Sendable {
    struct Request: Equatable {
        var sound: AlarmSound
        /// Wecker: immer über die eingebauten Lautsprecher, damit vergessene Kopfhörer ihn nicht verschlucken.
        var builtInSpeaker: Bool
        /// Darunter gilt das Gerät als zu leise und wird auf `volume` gestellt.
        var quietBelow: Float
        var volume: Float
        var fadeIn: TimeInterval
    }

    private let queue = DispatchQueue(label: "de.oskar.wecker.ton", qos: .userInitiated)
    // Nur auf `queue` benutzen
    private var request: Request?
    private var player: AVAudioPlayer?
    private var device = ""
    private var quiet = false
    private var watchesDevices = false
    private var displayAssertion = IOPMAssertionID(0)

    private static let holdsKey = "_macAlarms.volume"
    private static let quietLevel: Float = 0.12

    // MARK: Bedienung (von überall)

    func start(_ r: Request) {
        queue.async { [self] in
            guard r != request || player?.isPlaying != true else { return }
            // Neues Klingeln: Reste von früher abschließen, sonst gälte das Gerät als schon angehoben und bliebe zu leise
            if request == nil { restoreAll() }
            request = r
            play(fadeIn: r.fadeIn)
        }
    }

    /// Leiser, solange OSKAR zuhört oder spricht.
    func setQuiet(_ on: Bool) {
        queue.async { [self] in
            guard quiet != on else { return }
            quiet = on
            player?.setVolume(on ? Self.quietLevel : 1, fadeDuration: on ? 0.25 : 1.5)
        }
    }

    /// Regelmäßig während des Klingelns: Ist das Gerät verschwunden oder gewechselt, geht es auf dem nächsten weiter.
    func check() {
        queue.async { [self] in
            guard let r = request else { return }
            if player?.isPlaying != true || Self.target(r)?.uid != device { play(fadeIn: 0) }
            // Gar kein Ton möglich (kein Gerät, Datei kaputt): wenigstens der Hinweiston
            if player?.isPlaying != true { DispatchQueue.main.async { NSSound.beep() } }
        }
    }

    func stop() {
        queue.async { [self] in finish() }
    }

    /// Beim Beenden von OSKAR: sofort still und Lautstärke zurück. Wartet höchstens kurz – den Rest holt `recover` nach.
    func stopNow() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in finish(); done.signal() }
        _ = done.wait(timeout: .now() + 1.5)
    }

    /// Beim Start (nach einem Absturz) und danach, sobald ein Gerät zurückkommt: noch angehobene Lautstärke zurückstellen.
    func recover() {
        queue.async { [self] in
            restoreIfSilent()
            guard !watchesDevices else { return }
            watchesDevices = true
            var a = Self.address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue) { [weak self] _, _ in
                // Frisch verbundene Geräte melden ihre Lautstärke erst nach einem Moment
                self?.queue.asyncAfter(deadline: .now() + 1.5) { self?.restoreIfSilent() }
            }
        }
    }

    private func restoreIfSilent() { if request == nil { restoreAll() } }

    /// Bildschirm einschalten bzw. anlassen, wie bei einer Eingabe.
    func wakeDisplay() {
        queue.async { [self] in
            IOPMAssertionDeclareUserActivity("OSKAR Wecker" as CFString, kIOPMUserActiveLocal, &displayAssertion)
        }
    }

    // MARK: Abspielen (auf `queue`)

    private func finish() {
        request = nil
        player?.stop()
        player = nil
        device = ""
        quiet = false
        restoreAll()
    }

    private func play(fadeIn: TimeInterval) {
        guard let r = request else { return }
        player?.stop()
        player = nil
        let out = Self.target(r)
        device = out?.uid ?? ""
        // Gerät gewechselt: Das vorige bekommt seine Lautstärke gleich zurück
        restoreAll(except: device)
        for sound in [r.sound, .standard] {
            guard let url = sound.url, let p = try? AVAudioPlayer(contentsOf: url) else { continue }
            p.numberOfLoops = -1
            if r.builtInSpeaker, let out { p.currentDevice = out.uid }
            let level: Float = quiet ? Self.quietLevel : 1
            p.volume = fadeIn > 0 ? min(0.12, level) : level
            // Erst die Lautstärke, dann der Ton – sonst beginnt er stumm oder springt
            if let out { raise(out, r) }
            guard p.play() else { continue }
            if fadeIn > 0, !quiet { p.setVolume(1, fadeDuration: fadeIn) }
            player = p
            return
        }
    }

    // MARK: Lautstärke

    /// Merkt sich den alten Stand vor der Änderung dauerhaft, falls OSKAR währenddessen beendet wird oder abstürzt.
    private var holds: [String: VolumeHold] {
        get { UserDefaults.standard.data(forKey: Self.holdsKey).flatMap { try? JSONDecoder().decode([String: VolumeHold].self, from: $0) } ?? [:] }
        set {
            if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: Self.holdsKey) }
            else { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.holdsKey) }
        }
    }

    private func raise(_ out: Output, _ r: Request) {
        var all = holds
        // Schon angehoben (z. B. zweiter Wecker dazu): Was der Nutzer inzwischen verstellt hat, bleibt
        guard all[out.uid] == nil, let now = out.state, let up = VolumeHold.raise(now, quietBelow: r.quietBelow, to: r.volume) else { return }
        all[out.uid] = VolumeHold(original: now, raised: up)
        holds = all
        out.set(up, from: now)
        // Geräte runden auf ihre Stufen – verglichen wird später mit dem wirklich eingestellten Wert
        if let real = out.state { all[out.uid]?.raised = real; holds = all }
    }

    private func restoreAll(except keep: String = "") {
        var all = holds
        guard !all.isEmpty else { return }
        let present = Self.outputs()
        for (uid, hold) in all where uid != keep {
            // Gerät gerade weg: Eintrag behalten, bis es wieder da ist
            guard let out = present.first(where: { $0.uid == uid }), let now = out.state else { continue }
            if let old = hold.restore(from: now) { out.set(old, from: now) }
            all[uid] = nil
        }
        holds = all
    }

    // MARK: Geräte

    private struct Output {
        let id: AudioDeviceID
        let uid: String
        let internalSpeaker: Bool

        var state: VolumeState? {
            guard let v = MacRingAudio.read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, Float32(0)) else { return nil }
            let m = MacRingAudio.read(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, UInt32(0)) ?? 0
            return VolumeState(volume: v, muted: m != 0)
        }

        func set(_ new: VolumeState, from old: VolumeState) {
            if abs(new.volume - old.volume) > 0.001 {
                MacRingAudio.write(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(new.volume))
            }
            if new.muted != old.muted { MacRingAudio.write(id, kAudioDevicePropertyMute, UInt32(new.muted ? 1 : 0)) }
        }
    }

    private static func target(_ r: Request) -> Output? {
        if r.builtInSpeaker, let s = outputs().first(where: \.internalSpeaker) { return s }
        guard let id = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                            kAudioObjectPropertyScopeGlobal, AudioDeviceID(0)), id != 0 else { return nil }
        return output(id)
    }

    private static func outputs() -> [Output] {
        var a = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).compactMap(output)
    }

    private static func output(_ id: AudioDeviceID) -> Output? {
        var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0 else { return nil }
        var a = address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &name) == noErr, let uid = name?.takeRetainedValue() as String? else { return nil }
        // Die Kopfhörerbuchse zählt auch als „eingebaut“ – nur der Lautsprecher ('ispk') ist gemeint
        let builtIn = read(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn
        let source = read(id, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput, UInt32(0))
        return Output(id: id, uid: uid, internalSpeaker: builtIn && source == 0x6973_706B)
    }

    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ empty: T) -> T? {
        var a = address(s, scope), value = empty, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func write<T: BitwiseCopyable>(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ value: T) {
        var a = address(s, kAudioObjectPropertyScopeOutput), v = value
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue else { return }
        _ = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }
}
#endif
