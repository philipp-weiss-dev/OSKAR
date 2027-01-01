import AVFoundation
#if os(macOS)
import CoreAudio
#endif

/// Eine gemeinsame Audio-Engine für OSKARs Stimme – im Gesprächsmodus am Mac auch fürs Mikrofon.
///
/// Warum gemeinsam: Die Echounterdrückung (Voice Processing) kann OSKARs Stimme nur aus dem Mikrofon herausrechnen,
/// wenn Ein- und Ausgabe in derselben VPIO-Einheit laufen. Dann hört OSKAR beim Dazwischenreden den Nutzer statt sich selbst.
/// Mit Bluetooth-Mikrofon bleibt es bei getrennten Engines (dort hört OSKAR übers Mac-Mikrofon, siehe MicChoice).
@MainActor
final class AudioHub {
    static let shared = AudioHub()

    let engine = AVAudioEngine()
    /// Echounterdrückung aktiv → SpeechInput hängt sich an `engine.inputNode`.
    private(set) var voiceProcessing = false
    private var users = Set<String>()
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.users.isEmpty else { return }
                SpotifyService.log("Audio: Gerät geändert – Engine startet neu.")
                self.engine.prepare()
                try? self.engine.start()
            }
        }
    }

    /// Gesprächsmodus an/aus: Echounterdrückung für Lautsprecher-Betrieb (macOS; iOS macht das über den voiceChat-Modus).
    func setConversation(_ on: Bool) {
        #if os(macOS)
        let want = on && Prefs.echoCancel && !Self.defaultInputIsBluetooth()
        guard want != voiceProcessing else { return }
        let wasRunning = engine.isRunning
        engine.stop()
        do {
            try engine.inputNode.setVoiceProcessingEnabled(want)
            voiceProcessing = want
            if want {
                // Andere Apps nicht vom System ducken lassen – Musik regelt MusicDucker
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                    AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
            }
            SpotifyService.log("Audio: Echounterdrückung \(want ? "an" : "aus")")
        } catch {
            voiceProcessing = false
            SpotifyService.log("Audio: Echounterdrückung nicht verfügbar (\(error.localizedDescription))")
        }
        if wasRunning || !users.isEmpty { engine.prepare(); try? engine.start() }
        #endif
    }

    /// Engine läuft, solange mindestens ein Nutzer (Stimme, Mikrofon) sie braucht.
    /// - Returns: true, wenn die Engine gerade erst gestartet wurde (die Ausgabe braucht dann einen Moment).
    @discardableResult
    func use(_ who: String) throws -> Bool {
        users.insert(who)
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
            return true
        }
        return false
    }

    func release(_ who: String) {
        users.remove(who)
        if users.isEmpty, engine.isRunning { engine.stop() }
    }

    func isUsed(by who: String) -> Bool { users.contains(who) }
}

#if os(macOS)
extension AudioHub {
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
