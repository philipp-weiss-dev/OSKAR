import AVFoundation
import CoreImage
import Foundation
#if os(macOS)
import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
#endif

/// Woher OSKAR beim Mitschauen schaut: eine Kamera, der ganze Bildschirm oder ein einzelnes Fenster.
enum CopilotSourceChoice: Hashable, Codable {
    case camera(id: String)
    case screen
    case window(id: UInt32, title: String)

    var isScreen: Bool { if case .camera = self { return false }; return true }

    var label: String {
        switch self {
        case .camera(let id): return CopilotCamera.devices().first { $0.uniqueID == id }?.localizedName ?? "Kamera"
        case .screen: return "Bildschirm"
        case .window(_, let title): return title
        }
    }

    /// Gespeicherte Wahl je Profil („Hausaufgaben → Schreibtischansicht“).
    static func saved(for profile: String) -> CopilotSourceChoice? {
        guard let data = UserDefaults.standard.data(forKey: "copilotSource.\(profile)") else { return nil }
        return try? JSONDecoder().decode(CopilotSourceChoice.self, from: data)
    }

    func save(for profile: String) {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "copilotSource.\(profile)") }
    }
}

/// Liefert Bilder einer Quelle in gleichmäßigem Takt an den Abnehmer (lokales Auge).
protocol CopilotFrameSource: AnyObject {
    /// Wird auf einer Hintergrund-Warteschlange mit jedem neuen Bild aufgerufen.
    var onFrame: ((CGImage) -> Void)? { get set }
    func start() async throws
    func stop()
}

enum CopilotSourceError: LocalizedError {
    case noCamera, cameraDenied, screenDenied, blocked(String)
    var errorDescription: String? {
        switch self {
        case .noCamera: return "Keine Kamera gefunden."
        case .cameraDenied: return "OSKAR darf die Kamera nicht benutzen – bitte in den Systemeinstellungen unter Datenschutz → Kamera erlauben."
        case .screenDenied: return "OSKAR darf den Bildschirm nicht aufnehmen – bitte in den Systemeinstellungen unter Datenschutz → Bildschirmaufnahme erlauben."
        case .blocked(let app): return "„\(app)“ steht auf der Sperrliste – dort schaut OSKAR nicht hin."
        }
    }
}

// MARK: - Kamera

/// Kamera fürs Mitschauen: eingebaut, USB, iPhone (Continuity) oder Schreibtischansicht. ~3 Bilder pro Sekunde.
final class CopilotCamera: NSObject, CopilotFrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    var onFrame: ((CGImage) -> Void)?
    private let deviceID: String
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "oskar.copilot.camera")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var lastFrame = Date.distantPast
    private var frameCount = 0

    init(deviceID: String) { self.deviceID = deviceID }

    /// Alle nutzbaren Kameras, die passendste fürs Mitschauen zuerst.
    static func devices() -> [AVCaptureDevice] {
        #if os(macOS)
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .deskViewCamera]
        if #available(macOS 14.0, *) { types.append(.continuityCamera) }
        #else
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera]
        #endif
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        #if os(iOS)
        // Handy auf dem Ständer: Rückkamera zuerst
        return found.sorted { ($0.position == .back ? 0 : 1) < ($1.position == .back ? 0 : 1) }
        #else
        return found
        #endif
    }

    static func isDeskView(_ d: AVCaptureDevice) -> Bool {
        #if os(macOS)
        return d.deviceType == .deskViewCamera
        #else
        return false
        #endif
    }

    static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return
        case .notDetermined: if await AVCaptureDevice.requestAccess(for: .video) { return }
        default: break
        }
        throw CopilotSourceError.cameraDenied
    }

    func start() async throws {
        try await Self.authorize()
        guard let device = Self.devices().first(where: { $0.uniqueID == deviceID }) ?? Self.devices().first,
              let input = try? AVCaptureDeviceInput(device: device) else { throw CopilotSourceError.noCamera }
        queue.async { [self] in
            session.beginConfiguration()
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            if session.canAddInput(input) { session.addInput(input) }
            let out = AVCaptureVideoDataOutput()
            out.alwaysDiscardsLateVideoFrames = true
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            out.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(out) { session.addOutput(out) }
            #if os(iOS)
            if let c = out.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            #endif
            session.commitConfiguration()
            session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in
            onFrame = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frameCount += 1
        let now = Date()
        // Die ersten Bilder sind oft unterbelichtet (Kamera regelt noch); danach ~3 Bilder pro Sekunde
        guard frameCount > 8, now.timeIntervalSince(lastFrame) >= 0.33,
              let cb = onFrame, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        let image = CIImage(cvPixelBuffer: pixels)
        guard let cg = context.createCGImage(image, from: image.extent) else { return }
        cb(cg)
    }
}

// MARK: - Bildschirm

#if os(macOS)
/// Bildschirm oder ein Fenster, ~1 Bild pro Sekunde über ScreenCaptureKit. OSKARs eigene Fenster sind nie im Bild.
/// Schutz: Während ein Passwortfeld aktiv ist oder eine App der Sperrliste vorne steht, gibt es keine Bilder.
final class CopilotScreen: CopilotFrameSource, @unchecked Sendable {
    var onFrame: ((CGImage) -> Void)?
    private let windowID: UInt32?
    private var task: Task<Void, Never>?
    /// Grund, warum gerade nicht aufgenommen wird (nil = läuft).
    private(set) var pausedReason: String?

    /// Apps, die nie mitgeschaut werden (Bundle-ID-Anfänge). Einstellbar über UserDefaults „copilotBlocklist“.
    static let defaultBlocklist = [
        "com.1password", "com.agilebits", "com.bitwarden", "com.lastpass", "com.dashlane", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.apple.MobileSMS", "com.apple.mail", "net.whatsapp", "desktop.WhatsApp",
        "org.whispersystems.signal-desktop", "ru.keepcoder.Telegram", "com.moneymoney-app", "com.starmoney",
    ]
    static var blocklist: [String] {
        get { UserDefaults.standard.stringArray(forKey: "copilotBlocklist") ?? defaultBlocklist }
        set { UserDefaults.standard.set(newValue, forKey: "copilotBlocklist") }
    }

    init(windowID: UInt32?) { self.windowID = windowID }

    /// Fenster anderer Apps, die man als Quelle wählen kann.
    static func windows() async -> [(id: UInt32, title: String)] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        let own = Bundle.main.bundleIdentifier
        return content.windows
            .filter { $0.windowLayer == 0 && $0.frame.width > 200 && $0.frame.height > 150 && $0.owningApplication?.bundleIdentifier != own }
            .compactMap { w in
                guard let app = w.owningApplication else { return nil }
                if blocklist.contains(where: { app.bundleIdentifier.hasPrefix($0) }) { return nil }
                let title = (w.title ?? "").isEmpty ? app.applicationName : "\(app.applicationName) – \(w.title ?? "")"
                return (w.windowID, String(title.prefix(60)))
            }
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    func start() async throws {
        if !Self.hasPermission {
            CGRequestScreenCaptureAccess()
            throw CopilotSourceError.screenDenied
        }
        task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                await self?.grab()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        onFrame = nil
    }

    private func grab() async {
        guard let cb = onFrame else { return }
        if IsSecureEventInputEnabled() { pausedReason = "Passwortfeld aktiv"; return }
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        if let id = front?.bundleIdentifier, Self.blocklist.contains(where: { id.hasPrefix($0) }) {
            pausedReason = "\(front?.localizedName ?? id) ist gesperrt"
            return
        }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: windowID == nil) } catch {
            pausedReason = "Bildschirmaufnahme nicht erlaubt"
            #if DEBUG
            print("[OSKAR.Copilot] Bildschirminhalt: \(error.localizedDescription)")
            #endif
            return
        }
        let config = SCStreamConfiguration()
        config.showsCursor = true
        let filter: SCContentFilter
        if let windowID {
            guard let w = content.windows.first(where: { $0.windowID == windowID }) else { pausedReason = "Fenster geschlossen"; return }
            if let app = w.owningApplication?.bundleIdentifier, Self.blocklist.contains(where: { app.hasPrefix($0) }) { return }
            filter = SCContentFilter(desktopIndependentWindow: w)
            let scale = min(1, 1600 / max(w.frame.width, 1))
            config.width = Int(w.frame.width * 2 * scale)
            config.height = Int(w.frame.height * 2 * scale)
        } else {
            guard let display = content.displays.first else { return }
            let own = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            // Gesperrte Apps auch aus dem Gesamtbild herausnehmen, falls sie im Hintergrund sichtbar sind
            let blocked = content.applications.filter { app in Self.blocklist.contains { app.bundleIdentifier.hasPrefix($0) } }
            filter = SCContentFilter(display: display, excludingApplications: own + blocked, exceptingWindows: [])
            config.width = 1600
            config.height = Int(1600 * CGFloat(display.height) / CGFloat(max(display.width, 1)))
        }
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) } catch {
            pausedReason = "Bildschirmaufnahme nicht möglich"
            #if DEBUG
            print("[OSKAR.Copilot] Bildschirm: \(error.localizedDescription)")
            #endif
            return
        }
        pausedReason = nil
        cb(image)
    }
}
#endif
