import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
#if os(macOS)
import AppKit
#endif

/// Das lokale Auge beim Mitschauen: wertet jedes Bild der Quelle auf dem Gerät aus (nichts verlässt den Rechner)
/// und hält fest, *ob* etwas passiert – Bewegung, Hände, Person im Bild, Veränderung seit dem letzten Blick.
/// Ob daraus ein Schlüsselmoment wird, entscheidet die Sitzung anhand des Profils.
final class SceneEye: @unchecked Sendable {
    struct Snapshot {
        var frame: CGImage?
        var frameAt = Date.distantPast
        /// Letzte Aktivität (Bewegung/Hände bzw. Tippen/Klicken auf dem Bildschirm).
        var activeAt = Date.distantPast
        /// Seit dem letzten Blick gab es Aktivität.
        var activitySinceCheck = false
        /// Veränderung gegenüber dem Bild beim letzten Blick (0 = gleich, ~0,1 = deutlich, ≥ 0,2 = neue Szene).
        var change: Double = 0
        /// Wann zuletzt eine Person (oder Hände) zu sehen war – nur Kamera.
        var personAt = Date.distantPast
        var handsAt = Date.distantPast
        /// Bewegung zwischen den letzten beiden Bildern (für die Anzeige).
        var motion: Double = 0
        /// Wie lange schon eine Hand nah an der Kamera ruhig etwas hält (0 = gerade nicht) – „schau mal, das hier“.
        var heldSteady: TimeInterval = 0
        /// Abgelesene Zahl einer Anzeige (nur während einer Messwert-Wache) und wann.
        var reading: Double?
        var readingAt = Date.distantPast
    }

    let isScreen: Bool
    private let lock = NSLock()
    private var snap = Snapshot()
    private var previous: [Float]?
    private var reference: [Float]?
    private var frames = 0
    private var steadySince: Date?
    /// Messwert-Wache aktiv: Einheit, nach der auf der Anzeige gesucht wird („g“, „°C“ …, leer = egal).
    private var watchUnit: String?
    private var lastOCR = Date.distantPast

    func watch(unit: String?) { lock.lock(); watchUnit = unit; if unit == nil { snap.reading = nil }; lock.unlock() }

    init(isScreen: Bool) { self.isScreen = isScreen }

    var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return snap }

    /// Nach einem Blick: aktuelles Bild wird zur neuen Vergleichsgrundlage.
    func markChecked() {
        lock.lock(); defer { lock.unlock() }
        reference = previous
        snap.change = 0
        snap.activitySinceCheck = false
    }

    /// Ein neues Bild der Quelle (Hintergrund-Warteschlange).
    func feed(_ image: CGImage) {
        frames += 1
        let now = Date()
        let thumb = Self.thumbnail(image)
        var motion = 0.0
        if let prev = previous, let thumb { motion = Self.difference(prev, thumb) }

        var active = false
        var person = false, hands = false
        if isScreen {
            // Auf dem Bildschirm ist Aktivität Tippen/Klicken/Scrollen – nicht das Video, das im Hintergrund läuft
            #if os(macOS)
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            active = idle < 1.5
            #endif
        } else {
            // Kamera: Hände im Bild (alle Bilder) und Person (jedes dritte Bild, reicht für „ist noch jemand da“)
            let handReq = VNDetectHumanHandPoseRequest()
            handReq.maximumHandCount = 2
            var requests: [VNRequest] = [handReq]
            let bodyReq = VNDetectHumanRectanglesRequest()
            bodyReq.upperBodyOnly = true
            if frames % 3 == 0 { requests.append(bodyReq) }
            try? VNImageRequestHandler(cgImage: image).perform(requests)
            let seen = (handReq.results ?? []).filter { $0.confidence > 0.5 }
            hands = !seen.isEmpty
            // Nah an der Kamera = große Hand im Bild; ruhig gehalten = kaum Bewegung
            let near = seen.contains { obs in
                guard let pts = try? obs.recognizedPoints(.all).values.filter({ $0.confidence > 0.3 }), pts.count >= 5 else { return false }
                let xs = pts.map(\.location.x), ys = pts.map(\.location.y)
                return max((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0)) > 0.22
            }
            if near, motion < 0.03 { if steadySince == nil { steadySince = now } } else { steadySince = nil }
            person = hands || !(bodyReq.results ?? []).isEmpty
            // Kleine Schwankungen (Rauschen, Licht) zählen nicht als Bewegung
            active = motion > 0.018 || hands
        }

        // Messwert-Wache: Anzeige ablesen (Texterkennung auf dem Gerät, ~2× pro Sekunde)
        lock.lock(); let unit = watchUnit; lock.unlock()
        var reading: Double?
        if let unit, now.timeIntervalSince(lastOCR) >= 0.45 {
            lastOCR = now
            reading = Self.readDisplay(image, unit: unit)
        }

        lock.lock()
        if let reading { snap.reading = reading; snap.readingAt = now }
        if let thumb {
            previous = thumb
            if reference == nil { reference = thumb }
            if let ref = reference { snap.change = Self.difference(ref, thumb) }
        }
        snap.frame = image
        snap.frameAt = now
        snap.motion = motion
        if active { snap.activeAt = now; snap.activitySinceCheck = true }
        if person { snap.personAt = now }
        if hands { snap.handsAt = now }
        snap.heldSteady = steadySince.map { now.timeIntervalSince($0) } ?? 0
        lock.unlock()
    }

    // MARK: Anzeige ablesen

    /// Liest die wahrscheinlichste Zahl einer Anzeige: bevorzugt mit passender Einheit, sonst die größte Ziffernfolge im Bild.
    static func readDisplay(_ image: CGImage, unit: String) -> Double? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.minimumTextHeight = 0.03
        try? VNImageRequestHandler(cgImage: image).perform([req])
        let rx = try! NSRegularExpression(pattern: #"(-?\d{1,4}(?:[.,]\d{1,2})?)\s*(kg|g|ml|l|°c|°|c)?"#, options: [.caseInsensitive])
        var best: (value: Double, score: Double)?
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let text = cand.string.replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "o", with: "0")
            let ns = text as NSString
            for m in rx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let v = Double(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: ".")) else { continue }
                let u = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)).lowercased() : ""
                let unitMatch = !unit.isEmpty && (u == unit.lowercased() || (unit == "°C" && (u == "°" || u == "c" || u == "°c")))
                // Große Ziffern (Displays) und passende Einheit gewinnen
                let score = Double(obs.boundingBox.height) * (unitMatch ? 3 : 1) * Double(cand.confidence)
                if best == nil || score > best!.score { best = (v, score) }
            }
        }
        return best?.value
    }

    // MARK: Bildvergleich

    /// Kleines, weichgezeichnetes Graubild (48 × 36) – unempfindlich gegen Rauschen, schnell zu vergleichen.
    static func thumbnail(_ image: CGImage) -> [Float]? {
        let w = 48, h = 36
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Helligkeit normalisieren: Licht, das sich langsam ändert, soll nicht als Szenenwechsel gelten
        let values = px.map { Float($0) / 255 }
        let mean = values.reduce(0, +) / Float(values.count)
        return values.map { $0 - mean }
    }

    static func difference(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum: Float = 0
        for i in 0..<a.count { sum += abs(a[i] - b[i]) }
        return Double(sum / Float(a.count))
    }

    // MARK: Bild für den Upload

    /// Gesichter auf Wunsch verpixeln, verkleinern und als JPEG kodieren (Base64). `crisp` = mehr Auflösung (Handschrift).
    static func upload(_ image: CGImage, crisp: Bool, blurFaces: Bool) -> String? {
        let longSide: CGFloat = crisp ? 1568 : 1024
        var ci = CIImage(cgImage: image)
        if blurFaces { ci = Self.pixellateFaces(ci, source: image) }
        let scale = min(1, longSide / max(ci.extent.width, ci.extent.height))
        ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext(options: [.cacheIntermediates: false])
        guard let out = ctx.createCGImage(ci, from: ci.extent) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: crisp ? 0.8 : 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (data as Data).base64EncodedString()
    }

    /// Gesichter grob verpixeln – wichtig, wenn Kinder oder Mitbewohner im Bild sind.
    static func pixellateFaces(_ ci: CIImage, source: CGImage) -> CIImage {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: source).perform([req])
        guard let faces = req.results, !faces.isEmpty else { return ci }
        let extent = ci.extent
        let scale = max(extent.width, extent.height) / 24
        let pixellated = ci.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: scale, kCIInputCenterKey: CIVector(x: 0, y: 0)])
            .cropped(to: extent)
        var result = ci
        for f in faces {
            let b = f.boundingBox
            // etwas größer als das erkannte Gesicht (Haare, Kinn)
            let rect = CGRect(x: extent.minX + (b.minX - b.width * 0.2) * extent.width,
                              y: extent.minY + (b.minY - b.height * 0.25) * extent.height,
                              width: b.width * 1.4 * extent.width, height: b.height * 1.5 * extent.height)
            result = pixellated.cropped(to: rect).composited(over: result)
        }
        return result
    }
}
