#if os(iOS)
@preconcurrency import AVFoundation
import AudioToolbox
import Photos
import UIKit

/// Kamera-Fernauslöser: eigene Kameraansicht in OSKAR, die per Sprache Fotos und Videos auslöst und
/// direkt ins Fotoalbum speichert. Solange die Ansicht offen ist, hört OSKAR ständig auf kurze Befehle
/// („Foto“, „Selbstauslöser fünf“, „Video“, „Stopp“) und erkennt sie lokal – ohne Umweg übers Modell, damit
/// das Auslösen ohne Verzögerung kommt. Rückmeldung gibt es über Töne und die Anzeige, nicht über Sprache:
/// Gesprochenes landete sonst im Video und in der eigenen Spracherkennung.
@MainActor @Observable
final class CameraRemote {
    static let shared = CameraRemote()

    private(set) var isOpen = false
    private(set) var isRunning = false
    private(set) var position: AVCaptureDevice.Position = .back
    private(set) var isRecording = false
    private(set) var recordingSince: Date?
    /// Laufender Selbstauslöser: verbleibende Sekunden.
    private(set) var countdown: Int?
    private(set) var lastThumbnail: UIImage?
    /// Kurzer weißer Blitz in der Ansicht beim Auslösen.
    private(set) var flash = false
    /// Kurze Statuszeile („Foto gespeichert“, Fehler …).
    private(set) var status = ""
    /// Zuletzt Gehörtes (Live-Anzeige).
    private(set) var heard = ""
    private(set) var listening = false
    /// Gerade am Auslösen, Speichern oder Umschalten.
    private(set) var busy = false

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let photoOutput = AVCapturePhotoOutput()
    @ObservationIgnored private let movieOutput = AVCaptureMovieFileOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "oskar.camera.remote")
    @ObservationIgnored private var videoInput: AVCaptureDeviceInput?
    @ObservationIgnored private var audioInput: AVCaptureDeviceInput?
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var photoDelegates: [Int64: PhotoDelegate] = [:]
    @ObservationIgnored private var movieDelegate: MovieDelegate?
    @ObservationIgnored private var cancelTimer = false

    private init() {
        session.automaticallyConfiguresApplicationAudioSession = false // die Audio-Sitzung teilt sich die Kamera mit der Spracherkennung
    }

    // MARK: - Befehle (Werkzeug, direkte Sprachbefehle, Knöpfe)

    /// Führt einen Kamerabefehl aus und liefert den Ergebnissatz (bei Fehlern mit „Fehler“ am Anfang).
    func run(_ cmd: CameraCommand) async -> String {
        switch cmd {
        case .open(let pos):
            if let e = await open(position: pos) { return e }
            return "Kamera ist offen (\(positionName)). Sag „Foto“, „Selbstauslöser fünf“, „Video“ oder „Stopp“, zum Beenden „Kamera zu“."
        case .photo(let pos):
            if let e = await ensureOpen(position: pos) { return e }
            return await takePhoto()
        case .timer(let seconds, let video, let pos):
            if let e = await ensureOpen(position: pos) { return e }
            guard await runCountdown(seconds) else { return "Selbstauslöser abgebrochen." }
            return video ? await startVideo() : await takePhoto()
        case .videoStart(let pos):
            if let e = await ensureOpen(position: pos) { return e }
            return await startVideo()
        case .videoStop:
            if countdown != nil { cancelTimer = true; return "Selbstauslöser abgebrochen." }
            return await stopVideo()
        case .switchCamera(let pos):
            if let e = await ensureOpen(position: nil) { return e }
            return await switchCamera(to: pos)
        case .close:
            return await close()
        }
    }

    var positionName: String { position == .front ? "Frontkamera" : "Rückkamera" }

    // MARK: - Öffnen und Schließen

    /// Öffnet die Kameraansicht (falls nötig) und wartet, bis Bild und Belichtung stehen.
    private func ensureOpen(position pos: AVCaptureDevice.Position?) async -> String? {
        if !isOpen { return await open(position: pos) }
        if let pos, pos != position { let r = await switchCamera(to: pos); if r.hasPrefix("Fehler") { return r } }
        return nil
    }

    func open(position pos: AVCaptureDevice.Position? = nil) async -> String? {
        if isOpen {
            if let pos, pos != position { _ = await switchCamera(to: pos) }
            return nil
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return "Fehler: Kein Kamerazugriff erlaubt." }
        default: return "Fehler: Kein Kamerazugriff – in den Einstellungen unter OSKAR › Kamera erlauben."
        }
        if let pos { position = pos }
        guard let device = Self.device(at: position), let input = try? AVCaptureDeviceInput(device: device) else {
            return "Fehler: Keine Kamera gefunden."
        }
        SpeechOutput.shared.stop()
        prepareAudioSession()
        isOpen = true
        status = ""
        heard = ""
        busy = true
        let session = session, photoOutput = photoOutput
        await onQueue {
            session.beginConfiguration()
            session.sessionPreset = .photo
            for i in session.inputs { session.removeInput(i) }
            if session.canAddInput(input) { session.addInput(input) }
            if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            photoOutput.maxPhotoQualityPrioritization = .balanced
            if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last { photoOutput.maxPhotoDimensions = maxDim }
            session.commitConfiguration()
            session.startRunning()
        }
        videoInput = input
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        isRunning = session.isRunning
        // Belichtung und Fokus kurz einregeln lassen, sonst wird das erste Foto oft zu dunkel
        try? await Task.sleep(for: .milliseconds(900))
        busy = false
        guard isRunning else { isOpen = false; releaseAudioSession(); return "Fehler: Die Kamera ließ sich nicht starten." }
        startListening()
        return nil
    }

    func close() async -> String {
        guard isOpen else { return "Die Kamera ist schon zu." }
        cancelTimer = true
        var saved = ""
        if isRecording { saved = await stopVideo() + " " }
        stopListening()
        let session = session
        await onQueue { if session.isRunning { session.stopRunning() } }
        isRunning = false
        isOpen = false
        countdown = nil
        rotation = nil
        releaseAudioSession()
        return saved + "Kamera geschlossen."
    }

    // MARK: - Foto

    private func takePhoto() async -> String {
        guard isRunning else { return "Fehler: Die Kamera läuft nicht." }
        guard !isRecording else { return "Fehler: Während das Video läuft, geht kein Foto – erst „Stopp“ sagen." }
        busy = true
        defer { busy = false }
        let settings: AVCapturePhotoSettings = photoOutput.availablePhotoCodecTypes.contains(.hevc)
            ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc]) : AVCapturePhotoSettings()
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = .balanced
        if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           let c = photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(angle) {
            c.videoRotationAngle = angle
        }
        flashScreen()
        let data: Data? = await withCheckedContinuation { cont in
            let delegate = PhotoDelegate { cont.resume(returning: $0) }
            photoDelegates[settings.uniqueID] = delegate
            let output = photoOutput
            queue.async { output.capturePhoto(with: settings, delegate: delegate) }
        }
        photoDelegates[settings.uniqueID] = nil
        guard let data else { return show("Fehler: Das Foto ließ sich nicht aufnehmen.") }
        if let e = await Self.save({ req in req.addResource(with: .photo, data: data, options: nil) }) {
            return show(e)
        }
        lastThumbnail = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 240, height: 240))
        return show("Foto gespeichert.")
    }

    // MARK: - Video

    private func startVideo() async -> String {
        guard isRunning else { return "Fehler: Die Kamera läuft nicht." }
        guard !isRecording else { return "Das Video läuft schon." }
        busy = true
        defer { busy = false }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            ? AVCaptureDevice.default(for: .audio).flatMap { try? AVCaptureDeviceInput(device: $0) } : nil
        let session = session, movieOutput = movieOutput
        // Video braucht das .high-Profil; Foto bleibt bei .photo (volle Auflösung)
        await onQueue {
            session.beginConfiguration()
            session.sessionPreset = .high
            if let mic, session.canAddInput(mic) { session.addInput(mic) }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            session.commitConfiguration()
        }
        audioInput = mic
        guard session.outputs.contains(movieOutput) else { await restorePhotoMode(); return show("Fehler: Video wird hier nicht unterstützt.") }
        if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           let c = movieOutput.connection(with: .video), c.isVideoRotationAngleSupported(angle) {
            c.videoRotationAngle = angle
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OSKAR-\(UUID().uuidString).mov")
        let started: Bool = await withCheckedContinuation { cont in
            let delegate = MovieDelegate(onStart: { cont.resume(returning: true) })
            movieDelegate = delegate
            queue.async { movieOutput.startRecording(to: url, recordingDelegate: delegate) }
            // Start-Rückmeldung bleibt aus? Nach 3 s nicht ewig hängen.
            Task { try? await Task.sleep(for: .seconds(3)); delegate.giveUpStart { cont.resume(returning: false) } }
        }
        guard started else { await restorePhotoMode(); return show("Fehler: Die Videoaufnahme startete nicht.") }
        AudioServicesPlaySystemSound(1117) // Aufnahme-Start
        isRecording = true
        recordingSince = Date()
        return show("Video läuft.")
    }

    private func stopVideo() async -> String {
        guard isRecording, let delegate = movieDelegate else { return "Es läuft gerade kein Video." }
        busy = true
        defer { busy = false }
        let duration = Date().timeIntervalSince(recordingSince ?? Date())
        let movieOutput = movieOutput
        let url: URL? = await withCheckedContinuation { cont in
            if !delegate.whenFinished({ cont.resume(returning: $0) }) {
                queue.async { movieOutput.stopRecording() }
            }
        }
        AudioServicesPlaySystemSound(1118) // Aufnahme-Ende
        isRecording = false
        recordingSince = nil
        movieDelegate = nil
        await restorePhotoMode()
        guard let url else { return show("Fehler: Das Video ließ sich nicht speichern.") }
        let thumb = await Self.thumbnail(ofVideoAt: url)
        let options = PHAssetResourceCreationOptions()
        options.shouldMoveFile = true
        if let e = await Self.save({ req in req.addResource(with: .video, fileURL: url, options: options) }) { return show(e) }
        lastThumbnail = thumb ?? lastThumbnail
        let s = Int(duration.rounded())
        return show("Video gespeichert (\(s / 60):\(String(format: "%02d", s % 60))).")
    }

    private func restorePhotoMode() async {
        let session = session, movieOutput = movieOutput, mic = audioInput
        await onQueue {
            session.beginConfiguration()
            if let mic { session.removeInput(mic) }
            if session.outputs.contains(movieOutput) { session.removeOutput(movieOutput) }
            session.sessionPreset = .photo
            session.commitConfiguration()
        }
        audioInput = nil
    }

    // MARK: - Selbstauslöser und Umschalten

    /// Zählt sichtbar und hörbar herunter. false = abgebrochen.
    private func runCountdown(_ seconds: Int) async -> Bool {
        cancelTimer = false
        let total = min(max(seconds, 1), 60)
        for left in stride(from: total, to: 0, by: -1) {
            countdown = left
            // Letzte drei Sekunden schneller ticken, damit man den Moment kommen hört
            if left <= 3 {
                AudioServicesPlaySystemSound(1103)
                try? await Task.sleep(for: .milliseconds(500))
                if cancelTimer || !isOpen { break }
                AudioServicesPlaySystemSound(1103)
                try? await Task.sleep(for: .milliseconds(500))
            } else {
                AudioServicesPlaySystemSound(1103)
                try? await Task.sleep(for: .seconds(1))
            }
            if cancelTimer || !isOpen { break }
        }
        countdown = nil
        let ok = !cancelTimer && isOpen
        cancelTimer = false
        return ok
    }

    private func switchCamera(to pos: AVCaptureDevice.Position?) async -> String {
        guard !isRecording else { return "Fehler: Während das Video läuft, lässt sich die Kamera nicht wechseln." }
        let target = pos ?? (position == .back ? .front : .back)
        guard target != position || videoInput == nil else { return "Die \(positionName) ist schon aktiv." }
        guard let device = Self.device(at: target), let input = try? AVCaptureDeviceInput(device: device) else {
            return "Fehler: Diese Kamera gibt es hier nicht."
        }
        busy = true
        defer { busy = false }
        let session = session, photoOutput = photoOutput, old = videoInput
        await onQueue {
            session.beginConfiguration()
            if let old { session.removeInput(old) }
            if session.canAddInput(input) { session.addInput(input) } else if let old { session.addInput(old) }
            if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.last { photoOutput.maxPhotoDimensions = maxDim }
            session.commitConfiguration()
        }
        guard session.inputs.contains(input) else { return "Fehler: Die Kamera ließ sich nicht wechseln." }
        videoInput = input
        position = target
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        try? await Task.sleep(for: .milliseconds(500))
        return show("\(positionName) aktiv.")
    }

    private static func device(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .front
            ? [.builtInTrueDepthCamera, .builtInWideAngleCamera]
            : [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position).devices.first
    }

    // MARK: - Dauerndes Zuhören in der Kameraansicht

    private func startListening() {
        listenTask?.cancel()
        SpeechInput.shared.holdsAudioSession = true
        listenTask = Task { [weak self] in await self?.listenLoop() }
    }

    private func stopListening() {
        listenTask?.cancel()
        listenTask = nil
        if listening { SpeechInput.shared.cancel() }
        listening = false
        heard = ""
        SpeechInput.shared.holdsAudioSession = false
    }

    private func listenLoop() async {
        while isOpen && !Task.isCancelled {
            // Während des Selbstauslösers, beim Speichern oder wenn OSKAR spricht nicht zuhören
            while isOpen && !Task.isCancelled && (countdown != nil || SpeechOutput.shared.isSpeaking) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard isOpen, !Task.isCancelled else { break }
            do {
                SpeechInput.shared.onPartial = { [weak self] in self?.heard = $0 }
                SpeechInput.shared.onLikelyComplete = nil
                SpeechInput.shared.onBackchannelMoment = nil
                listening = true
                let text = try await SpeechInput.shared.listen(silence: 0.6)
                listening = false
                guard isOpen, !Task.isCancelled else { break }
                await handleHeard(text)
            } catch {
                listening = false
                guard isOpen, !Task.isCancelled else { break }
                if !(error is CancellationError) { _ = show("Fehler: \(error.localizedDescription)") }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func handleHeard(_ text: String) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        heard = t
        guard let cmd = CameraCommand.match(t, cameraOpen: true, recording: isRecording) else {
            // Gespräche im Hintergrund nicht kommentieren – nur kurz zeigen, was geht
            if t.split(separator: " ").count <= 4 { _ = show("Nicht erkannt – z. B. „Foto“, „Selbstauslöser 5“, „Video“, „Stopp“.") }
            return
        }
        // Während Speichern/Umschalten nur „Stopp“ annehmen
        if busy, cmd != .videoStop { return }
        let r = await run(cmd)
        AgentJournal.log("camera", input: cmd.toolInput, output: r.hasPrefix("Fehler") ? .error(r) : .text(r))
    }

    // MARK: - Audio

    /// Eine gemeinsame Audio-Sitzung für Spracherkennung und Videoton, die während der Kameraansicht aktiv bleibt.
    private func prepareAudioSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
        try? s.setActive(true)
    }

    private func releaseAudioSession() {
        SpeechInput.shared.holdsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Helfer

    @discardableResult
    private func show(_ text: String) -> String {
        status = text
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.status == text else { return }
            self?.status = ""
        }
        return text
    }

    private func flashScreen() {
        flash = true
        Task { [weak self] in try? await Task.sleep(for: .milliseconds(120)); self?.flash = false }
    }

    private func onQueue(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { work(); cont.resume() }
        }
    }

    /// Speichert ins Fotoalbum (nur Hinzufügen-Recht nötig). nil = gespeichert, sonst Fehlertext.
    private static func save(_ build: @escaping @Sendable (PHAssetCreationRequest) -> Void) async -> String? {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard status == .authorized || status == .limited else {
            return "Fehler: OSKAR darf nicht ins Fotoalbum speichern – in den Einstellungen unter OSKAR › Fotos erlauben."
        }
        do {
            try await PHPhotoLibrary.shared().performChanges { build(PHAssetCreationRequest.forAsset()) }
            return nil
        } catch {
            return "Fehler: Speichern im Album fehlgeschlagen (\(error.localizedDescription))."
        }
    }

    private static func thumbnail(ofVideoAt url: URL) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        return (try? await gen.image(at: .zero).image).map { UIImage(cgImage: $0) }
    }
}

// MARK: - Delegates

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let done: (Data?) -> Void
    init(done: @escaping (Data?) -> Void) { self.done = done }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        done(error == nil ? photo.fileDataRepresentation() : nil)
    }
}

private final class MovieDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onStart: (() -> Void)?
    private var onFinish: ((URL?) -> Void)?
    private var result: URL??
    init(onStart: @escaping () -> Void) { self.onStart = onStart }

    /// Start-Rückmeldung genau einmal geben (vom Delegate oder als Zeitüberschreitung).
    private func takeStart() -> (() -> Void)? {
        lock.lock(); defer { lock.unlock() }
        let s = onStart; onStart = nil; return s
    }
    func giveUpStart(_ fail: () -> Void) { if takeStart() != nil { fail() } }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        takeStart()?()
    }
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        // Ein „Fehler“ mit erfolgreich beendeter Datei (z. B. maximale Länge erreicht) ist trotzdem ein gültiges Video
        let ok = error == nil || ((error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false)
        let url = ok ? outputFileURL : nil
        lock.lock()
        let finish = onFinish
        if finish == nil { result = .some(url) } // Aufnahme endete von selbst (z. B. Unterbrechung) – Ergebnis aufheben
        lock.unlock()
        if let finish { DispatchQueue.main.async { finish(url) } }
    }

    /// Ergebnis abholen: sofort, wenn die Aufnahme schon zu Ende ist, sonst sobald sie endet.
    func whenFinished(_ handler: @escaping (URL?) -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let r = result { DispatchQueue.main.async { handler(r) }; return true }
        onFinish = handler
        return false
    }
}

// MARK: - Sprachbefehle

/// Kurze Kamerabefehle, lokal erkannt. Bei offener Kamera reichen einzelne Wörter („Foto“, „Stopp“, „Cheese“);
/// bei geschlossener Kamera nur eindeutige Sätze („mach ein Foto“, „Selbstauslöser in 5 Sekunden“, „Kamera öffnen“).
enum CameraCommand: Equatable {
    case open(AVCaptureDevice.Position?)
    case photo(AVCaptureDevice.Position?)
    case timer(seconds: Int, video: Bool, AVCaptureDevice.Position?)
    case videoStart(AVCaptureDevice.Position?)
    case videoStop
    case switchCamera(AVCaptureDevice.Position?)
    case close

    /// Für Werkzeug-Protokoll und Verlauf.
    var toolInput: JSON {
        func pos(_ p: AVCaptureDevice.Position?) -> JSON { p == .front ? "front" : p == .back ? "back" : .null }
        switch self {
        case .open(let p): return ["action": "open", "camera": pos(p)]
        case .photo(let p): return ["action": "photo", "camera": pos(p)]
        case .timer(let s, let v, let p): return ["action": "timer", "seconds": .int(s), "video": .bool(v), "camera": pos(p)]
        case .videoStart(let p): return ["action": "video_start", "camera": pos(p)]
        case .videoStop: return ["action": "video_stop"]
        case .switchCamera(let p): return ["action": "switch", "camera": pos(p)]
        case .close: return ["action": "close"]
        }
    }

    /// Aus dem Werkzeugaufruf des Modells.
    static func from(tool input: JSON) -> CameraCommand? {
        let p: AVCaptureDevice.Position? = {
            switch (input["camera"]?.string ?? "").lowercased() {
            case "front", "vorne", "selfie": return .front
            case "back", "hinten", "rück": return .back
            default: return nil
            }
        }()
        switch (input["action"]?.string ?? "").lowercased() {
        case "open": return .open(p)
        case "photo": return .photo(p)
        case "timer": return .timer(seconds: input["seconds"]?.int ?? 3, video: input["video"]?.bool ?? false, p)
        case "video_start": return .videoStart(p)
        case "video_stop": return .videoStop
        case "switch": return .switchCamera(p)
        case "close": return .close
        default: return nil
        }
    }

    private static let numbers: [String: Int] = [
        "eins": 1, "ein": 1, "einer": 1, "einen": 1, "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8,
        "neun": 9, "zehn": 10, "elf": 11, "zwölf": 12, "fünfzehn": 15, "zwanzig": 20, "dreißig": 30,
        "one": 1, "two": 2, "three": 3, "five": 5, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30,
    ]

    static func match(_ raw: String, cameraOpen: Bool, recording: Bool) -> CameraCommand? {
        var t = raw.lowercased()
            .replacingOccurrences(of: "[.!?,;:„“\"«»]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        for p in ["hey oskar ", "oskar ", "okay ", "ok ", "bitte ", "kannst du ", "könntest du ", "würdest du ", "jetzt ", "so ", "und "] where t.hasPrefix(p) {
            t.removeFirst(p.count)
        }
        for s in [" bitte", " oskar", " jetzt", " mal", " please"] where t.hasSuffix(s) { t.removeLast(s.count) }
        t = t.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.split(separator: " ").count <= 10 else { return nil }
        func has(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        func full(_ p: String) -> Bool { has("^(?:\(p))$") }

        let pos: AVCaptureDevice.Position? =
            has(#"\b(selfie|front ?kamera|vorder ?kamera|vordere|vorne|front)\b"#) ? .front
            : has(#"\b(rück ?kamera|hintere|hinten|haupt ?kamera)\b"#) ? .back : nil

        // Selbstauslöser / „Foto in fünf Sekunden“
        let timerWord = has(#"\b(selbst ?auslöser|timer|countdown)\b"#)
        let inSeconds = t.range(of: #"\b(?:in|nach|auf|mit)? ?(\d{1,2}|[a-zäöüß]+) (?:sekunden?|sek|seconds?)\b"#, options: .regularExpression)
        if timerWord || (inSeconds != nil && has(#"\b(foto|bild|photo|picture|video|aufnahme|selfie|auslös)"#)) {
            var seconds = 3
            if let r = inSeconds {
                let num = String(t[r]).split(separator: " ").first { Int($0) != nil || numbers[String($0)] != nil }
                if let n = num { seconds = Int(n) ?? numbers[String(n)] ?? 3 }
            } else if let r = t.range(of: #"(?:selbst ?auslöser|timer|countdown)(?: (?:in|auf|von|mit))? (\d{1,2}|[a-zäöüß]+)"#, options: .regularExpression) {
                let last = String(t[r]).split(separator: " ").last.map(String.init) ?? ""
                seconds = Int(last) ?? numbers[last] ?? 3
            }
            // Nur Selbstauslöser ohne Foto/Video-Bezug bei geschlossener Kamera wäre z. B. ein Küchentimer → nicht hier
            if timerWord, !cameraOpen, !has(#"\b(selbst ?auslöser|foto|bild|photo|video|selfie|kamera)"#) { return nil }
            let video = has(#"\b(video|aufnahme|film)"#)
            return .timer(seconds: seconds, video: video, pos)
        }

        // Video
        let videoStart = full(#"(?:(?:ein |das )?video|aufnahme|film(?:en)?)(?: (?:starten|start|an|ab|los|beginnen|aufnehmen))?"#)
            || has(#"\b(?:starte?|beginne?|mach|nimm|dreh)(?: jetzt)?(?: (?:mal|ein|das|eine|die))? ?(?:video|aufnahme|film)\b"#)
            || has(#"\b(?:video|film) (?:auf ?nehmen|drehen|aufzeichnen)\b"#)
            || full("(?:start )?recording|record(?: a video)?|start (?:the )?video|action|und action|kamera läuft")
        let videoStop = has(#"\b(?:video|aufnahme|film) (?:stopp?(?:en)?|beenden|aus|ende|anhalten)\b"#)
            || has(#"\b(?:stopp?e?|beende|halte?) (?:das |die )?(?:video|aufnahme|film)\b"#)
            || full("stop recording|stop the video|cut")
        if videoStop { return .videoStop }
        if videoStart, !has(#"\b(?:stopp|stop|beend)"#) { return recording ? nil : .videoStart(pos) }

        // Kamera öffnen / schließen / wechseln
        if has(#"\b(?:kamera|fernauslöser|kameramodus|camera)\b"#) {
            if has(#"\b(?:zu|schließ\w*|aus|beend\w*|weg|close)\b"#) { return .close }
            if has(#"\b(?:wechsel\w*|umdreh\w*|umschalt\w*|ander\w*|switch|flip|dreh\w*)\b"#) { return .switchCamera(pos) }
            if pos != nil, cameraOpen, !has(#"\b(?:foto|bild)\b"#) { return .switchCamera(pos) }
            if has(#"\b(?:öffn\w*|an|starte?n?|auf|zeig\w*|open|mach)\b"#) || full("(?:die )?(?:kamera|fernauslöser|kameramodus)") {
                return cameraOpen ? (pos.map { .switchCamera($0) } ?? nil) : .open(pos)
            }
        }

        // Foto
        let photoSentence = has(#"\b(?:mach|nimm|schieß|knips|nehm)\w* (?:\w+ )?(?:ein |noch ein |mal ein )?(?:foto|bild|selfie|photo|schnappschuss)\b"#)
            || has(#"\b(?:foto|bild|selfie) (?:machen|schießen|aufnehmen|knipsen)\b"#)
            || full("(?:take a |take )?(?:photo|picture|selfie)|fotografier\\w*(?: uns| mich)?|(?:ein |noch ein )?selfie")
        if photoSentence { return recording ? nil : .photo(has(#"\bselfie\b"#) ? .front : pos) }

        // Nur bei offener Kamera: einzelne Wörter
        guard cameraOpen else { return nil }
        if recording, full("stopp?|halt|ende|aus|fertig|schluss|aufhören|danke|stop|cut|aus jetzt") { return .videoStop }
        if !recording, full("(?:noch )?(?:ein |eins |mal )?(?:foto|bild)|cheese|käse|chiis|chees|klick|knips|auslösen|auslöser|schnappschuss|bitte lächeln|lächeln|smile|shoot|snap|und klick|noch eins|nochmal|noch mal") {
            return .photo(nil)
        }
        if !recording, full("(?:das war's|das wars|fertig|schließen|beenden|tschüss|ende|schluss)(?: danke)?") { return .close }
        if full("umdrehen|wechseln|andere seite|selfie ?modus|vorne|hinten|front|rück|(?:front|rück|selfie|vorder|haupt) ?kamera") { return .switchCamera(pos) }
        return nil
    }
}
#endif
