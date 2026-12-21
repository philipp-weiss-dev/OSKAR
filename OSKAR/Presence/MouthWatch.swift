#if os(macOS)
import AVFoundation
import Vision

/// Kamera als Gesprächssignal (Einstellung „Kamera als Gesprächssignal“, nur im Gesprächsmodus):
/// Bewegt sich der Mund noch, ist der Nutzer nicht fertig – auch wenn es gerade still ist (Nachdenken mit offenem Mund,
/// leises Weitersprechen). So erkennen Menschen, wann sie dran sind.
///
/// Leichtgewichtig: kleine Auflösung, ~8 Bilder pro Sekunde, nur Lippen-Landmarken. Bilder werden nicht gespeichert.
final class MouthWatch: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let shared = MouthWatch()

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "oskar.mouthwatch")
    private let lock = NSLock()
    private var samples: [(t: Date, open: Double)] = []
    private var lastFrame = Date.distantPast
    private var lastFace = Date.distantPast
    private var configured = false
    private(set) var running = false

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        running = true
        queue.async { [self] in
            if !configured { configure() }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        lock.lock()
        running = false
        samples.removeAll()
        lock.unlock()
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    /// Mund bewegt sich gerade (letzte ~0,5 s) – nil, wenn kein Gesicht zu sehen ist.
    var mouthMoving: Bool? {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(lastFace) < 0.6 else { return nil }
        let recent = samples.filter { now.timeIntervalSince($0.t) < 0.5 }.map(\.open)
        guard recent.count >= 3 else { return nil }
        let mean = recent.reduce(0, +) / Double(recent.count)
        let sd = sqrt(recent.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(recent.count))
        // Sprechen: Öffnung schwankt deutlich; reines Offenlassen (Staunen) zählt nicht
        return sd > 0.035
    }

    private func configure() {
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .low
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { session.commitConfiguration(); return }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastFrame) > 0.12, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastFrame = now
        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels).perform([request])
        guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
              let inner = face.landmarks?.innerLips?.normalizedPoints, let outer = face.landmarks?.outerLips?.normalizedPoints,
              !inner.isEmpty, !outer.isEmpty else { return }
        let width = (outer.map(\.x).max() ?? 0) - (outer.map(\.x).min() ?? 0)
        let height = (inner.map(\.y).max() ?? 0) - (inner.map(\.y).min() ?? 0)
        guard width > 0 else { return }
        lock.lock()
        lastFace = now
        samples.append((now, Double(height / width)))
        if samples.count > 30 { samples.removeFirst(samples.count - 30) }
        lock.unlock()
        // Wo sitzt der Nutzer? Der Schwarm schaut dorthin. Das Kamerabild ist nicht gespiegelt: Wer sich (aus seiner Sicht)
        // nach rechts bewegt, wandert im Bild nach links. Die Kamera sitzt über dem Bildschirm → Gesicht meist leicht oben.
        let box = face.boundingBox
        let point = SIMD2<Float>(Float(0.5 - box.midX) * 2, Float(box.midY - 0.6) * 2)
        DispatchQueue.main.async { SwarmSignal.shared.face = (point, now) }
    }
}
#endif
