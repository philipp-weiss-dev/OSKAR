import Foundation
import CoreVideo
import Vision

/// Wie die Mundausschnitte für das englische Lippenlese-Netz ausgerichtet werden.
public enum MouthAlignment: String, CaseIterable, Sendable, Codable {
    /// Bisheriger Weg: live, Glättung nur über zurückliegende Bilder, Nase als Schwerpunkt der Nasenkontur.
    case legacy
    /// Wie Auto-AVSR mit MediaPipe: Augenmitten, Nasenunterkante, Lippenmitte; Glättung über ±6 Bilder (davor und danach).
    case fourPoint
    /// Wie die Trainingsdaten (RetinaFace + FAN): Augen- und Mundwinkel, Nasenunterkante; Glättung über ±6 Bilder.
    case sevenPoint

    /// Für freies Lesen genutzt.
    nonisolated(unsafe) public static var standard: MouthAlignment = .fourPoint

    public var label: String {
        switch self {
        case .legacy: "bisher"
        case .fourPoint: "4 Punkte"
        case .sevenPoint: "7 Punkte"
        }
    }
}

/// Ein Kamerabild für die spätere Ausrichtung: Landmarken plus Graustufen-Ausschnitt ums Gesicht.
/// So kann der Mund nach der Aufnahme mit beidseitiger Glättung ausgeschnitten werden – wie im Original,
/// das immer das ganze Video kennt.
struct FaceFrame: Sendable {
    var gray: [UInt8]
    var x0: Int, y0: Int, w: Int, h: Int
    /// Auge links (im Bild), Auge rechts, Nasenunterkante, Lippenmitte
    var four: [SIMD2<Double>]
    /// Augenwinkel (36, 39, 42, 45), Nasenunterkante (31–35), Mundwinkel (48, 54)
    var seven: [SIMD2<Double>]
    /// Mitte aller Lippenpunkte (48–67)
    var lips: SIMD2<Double>

    /// Durchschnittsgesicht von Auto-AVSR (`20words_mean_face.npy`, 256×256).
    static let ref4: [SIMD2<Double>] = [
        SIMD2(102.0739, 94.2723), SIMD2(156.3613, 93.5782), SIMD2(129.0037, 135.9034), SIMD2(129.3134, 157.8230),
    ]
    static let ref7: [SIMD2<Double>] = [
        SIMD2(92.5225, 94.3688), SIMD2(112.7724, 94.9436), SIMD2(145.5251, 94.5350), SIMD2(166.6771, 93.5656),
        SIMD2(129.0037, 135.9034), SIMD2(107.1676, 157.1961), SIMD2(152.1928, 156.9871),
    ]

}

extension FaceFrame {
    init?(_ pixels: CVPixelBuffer, face: VNFaceObservation) {
        let iw = CVPixelBufferGetWidth(pixels), ih = CVPixelBufferGetHeight(pixels)
        let size = CGSize(width: iw, height: ih)
        guard let lm = face.landmarks, let le = lm.leftEye, let re = lm.rightEye, let nose = lm.nose,
              let outer = lm.outerLips, let inner = lm.innerLips else { return nil }
        func pts(_ r: VNFaceLandmarkRegion2D) -> [SIMD2<Double>] {
            r.pointsInImage(imageSize: size).map { SIMD2(Double($0.x), Double(ih) - Double($0.y)) } // Ursprung oben links
        }
        func mean(_ p: [SIMD2<Double>]) -> SIMD2<Double> { p.reduce(.zero, +) / Double(max(1, p.count)) }
        var eyeA = pts(le), eyeB = pts(re), nosePts = pts(nose), outerPts = pts(outer)
        let lipPts = outerPts + pts(inner)
        guard eyeA.count >= 3, eyeB.count >= 3, nosePts.count >= 3, outerPts.count >= 3 else { return nil }
        if mean(eyeA).x > mean(eyeB).x { swap(&eyeA, &eyeB) } // linkes Bild-Auge zuerst, wie die Referenz
        let ea = mean(eyeA), eb = mean(eyeB)
        // Achsen des Gesichts: quer (Auge → Auge) und nach unten
        var u = eb - ea
        let len = (u.x * u.x + u.y * u.y).squareRoot()
        guard len > 4 else { return nil }
        u /= len
        let d = SIMD2(-u.y, u.x)
        func along(_ p: SIMD2<Double>, _ a: SIMD2<Double>) -> Double { p.x * a.x + p.y * a.y }

        // Nasenunterkante: unterste Reihe der Nasenkontur (entspricht FAN-Punkten 31–35)
        let nd = nosePts.map { along($0, d) }
        let lo = nd.min()!, hi = nd.max()!
        let bottom = zip(nosePts, nd).filter { $0.1 >= hi - 0.25 * (hi - lo) }.map(\.0)
        let noseBottom = mean(bottom.isEmpty ? nosePts : bottom)
        let lipsCenter = mean(lipPts)

        func extreme(_ p: [SIMD2<Double>], max isMax: Bool) -> SIMD2<Double> {
            isMax ? p.max { along($0, u) < along($1, u) }! : p.min { along($0, u) < along($1, u) }!
        }
        four = [ea, eb, noseBottom, lipsCenter]
        seven = [extreme(eyeA, max: false), extreme(eyeA, max: true), extreme(eyeB, max: false), extreme(eyeB, max: true),
                 noseBottom, extreme(outerPts, max: false), extreme(outerPts, max: true)]
        lips = lipsCenter

        // Graustufen-Ausschnitt um den Mund – groß genug für den 96er-Ausschnitt samt Glättung
        let faceW = Double(face.boundingBox.width) * Double(iw)
        let half = max(40, 0.8 * faceW)
        let xa = max(0, Int(lipsCenter.x - half)), xb = min(iw, Int(lipsCenter.x + half))
        let ya = max(0, Int(lipsCenter.y - half)), yb = min(ih, Int(lipsCenter.y + half))
        guard xb - xa > 8, yb - ya > 8 else { return nil }
        x0 = xa; y0 = ya; w = xb - xa; h = yb - ya

        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(pixels)
        let src = base.assumingMemoryBound(to: UInt8.self)
        var g = [UInt8](repeating: 0, count: w * h)
        let (W, H, X0, Y0) = (w, h, x0, y0)
        g.withUnsafeMutableBufferPointer { out in
            for y in 0..<H {
                let line = src + (Y0 + y) * row + X0 * 4
                for x in 0..<W {
                    let p = line + x * 4 // BGRA → Grau wie cv2 (0,299 R + 0,587 G + 0,114 B)
                    let v = 0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2])
                    out[y * W + x] = UInt8(min(255, v.rounded()))
                }
            }
        }
        gray = g
    }

}

extension FaceFrame {
    /// Grauwert an einer Bildposition (bilinear), außerhalb schwarz wie im Original.
    @inline(__always) func sample(_ x: Double, _ y: Double) -> Double {
        let fx = floor(x), fy = floor(y)
        let ix = Int(fx) - x0, iy = Int(fy) - y0
        let dx = x - fx, dy = y - fy
        @inline(__always) func at(_ a: Int, _ b: Int) -> Double {
            guard a >= 0, b >= 0, a < w, b < h else { return 0 }
            return Double(gray[b * w + a])
        }
        return at(ix, iy) * (1 - dx) * (1 - dy) + at(ix + 1, iy) * dx * (1 - dy)
             + at(ix, iy + 1) * (1 - dx) * dy + at(ix + 1, iy + 1) * dx * dy
    }
}

/// Gesichtsbilder einer Äußerung – daraus entstehen die Mundausschnitte (je nach `MouthAlignment`).
public struct FaceTrack: Sendable {
    var frames: [FaceFrame]
    public var fps: Double
    public var count: Int { frames.count }

    /// Mundausschnitte wie die Auto-AVSR-Vorverarbeitung: Glättung der Landmarken über ±6 Bilder (Lage vom aktuellen
    /// Bild), Ähnlichkeitstransformation aufs Durchschnittsgesicht, 96×96 um die Lippenmitte, davon die mittleren 88×88.
    /// Ist das Gesicht größer als in den Trainingsvideos, wird gemittelt statt nur punktuell abgetastet (kein Flimmern).
    public func clip(_ alignment: MouthAlignment) -> MouthClip? {
        guard alignment != .legacy, !frames.isEmpty else { return nil }
        let n = frames.count, side = MouthClip.size
        let ref = alignment == .sevenPoint ? FaceFrame.ref7 : FaceFrame.ref4
        func points(_ f: FaceFrame) -> [SIMD2<Double>] { alignment == .sevenPoint ? f.seven : f.four }
        func mean(_ p: [SIMD2<Double>]) -> SIMD2<Double> { p.reduce(.zero, +) / Double(p.count) }
        let qm = mean(ref)
        var out = Data(count: n * side * side)
        out.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                let m = min(6, i, n - 1 - i)
                let window = frames[(i - m)...(i + m)]
                let k = points(frames[i]).count
                var smooth = (0..<k).map { j in window.reduce(SIMD2<Double>.zero) { $0 + points($1)[j] } / Double(window.count) }
                var lips = window.reduce(SIMD2<Double>.zero) { $0 + $1.lips } / Double(window.count)
                // Lage vom aktuellen Bild, Form geglättet
                let shift = mean(points(frames[i])) - mean(smooth)
                smooth = smooth.map { $0 + shift }
                lips += shift

                // Ähnlichkeitstransformation q = A·p + t (kleinste Quadrate)
                let pm = mean(smooth)
                var a = 0.0, b = 0.0, nn = 0.0
                for j in 0..<k {
                    let p = smooth[j] - pm, q = ref[j] - qm
                    a += p.x * q.x + p.y * q.y
                    b += p.x * q.y - p.y * q.x
                    nn += p.x * p.x + p.y * p.y
                }
                guard nn > 1 else { continue }
                let c = a / nn, s = b / nn
                let t = qm - SIMD2(c * pm.x - s * pm.y, s * pm.x + c * pm.y)
                let mc = SIMD2(c * lips.x - s * lips.y, s * lips.x + c * lips.y) + t
                let x0 = mc.x.rounded() - 48 + 4, y0 = mc.y.rounded() - 48 + 4
                let det = c * c + s * s
                let ic = c / det, isn = s / det
                // Quellpixel pro Zielpixel → so viele Teilproben je Richtung mitteln (höchstens 3×3)
                let ratio = 1 / det.squareRoot()
                let sub = max(1, min(3, Int(ratio.rounded(.up))))
                let step = 1 / Double(sub), off = step / 2 - 0.5
                let f = frames[i]
                let base = i * side * side
                for v in 0..<side {
                    for u in 0..<side {
                        var acc = 0.0
                        for sy in 0..<sub {
                            for sx in 0..<sub {
                                let q = SIMD2(x0 + Double(u) + off + Double(sx) * step,
                                              y0 + Double(v) + off + Double(sy) * step) - t
                                acc += f.sample(ic * q.x + isn * q.y, -isn * q.x + ic * q.y)
                            }
                        }
                        dst[base + v * side + u] = UInt8(max(0, min(255, (acc / Double(sub * sub)).rounded())))
                    }
                }
            }
        }
        return MouthClip(gray: out, count: n, fps: fps)
    }
}

public extension MouthClip {
    /// Auf eine feste Bildrate umgerechnet (wie das Netz es sieht: 25 Bilder/s) – z. B. zum Speichern für Messungen.
    func resampled(to target: Double = 25) -> MouthClip {
        let px = Self.size * Self.size
        let n = max(1, Int((Double(count) / max(fps, 1) * target).rounded()))
        var out = Data(count: n * px)
        out.withUnsafeMutableBytes { dst in
            gray.withUnsafeBytes { src in
                for i in 0..<n {
                    let s = min(count - 1, Int((Double(i) + 0.5) * fps / target))
                    dst.baseAddress!.advanced(by: i * px).copyMemory(from: src.baseAddress!.advanced(by: s * px), byteCount: px)
                }
            }
        }
        return MouthClip(gray: out, count: n, fps: target)
    }
}
