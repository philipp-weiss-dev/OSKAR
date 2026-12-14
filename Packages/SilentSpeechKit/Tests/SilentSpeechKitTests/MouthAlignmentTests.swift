import XCTest
@testable import SilentSpeechKit

final class MouthAlignmentTests: XCTestCase {
    /// Bild = Durchschnittsgesicht in doppelter Größe, verschoben: der Ausschnitt muss genau die Mundgegend treffen
    /// (Grauwert codiert die Position) und über 2×2 Teilproben mitteln.
    func testClipFindsMouthAtDoubleScale() throws {
        let scale = 2.0, off = SIMD2(30.0, 40.0)
        let w = 600, h = 600
        // Grauwert = Spalte im Durchschnittsgesicht (x/2 − 15) → nach der Ausrichtung bekannt
        var gray = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { gray[y * w + x] = UInt8(max(0, min(255, (Double(x) - off.x) / scale))) } }
        func map(_ p: [SIMD2<Double>]) -> [SIMD2<Double>] { p.map { $0 * scale + off } }
        let lips = SIMD2(129.3134, 157.8230) * scale + off
        let f = FaceFrame(gray: gray, x0: 0, y0: 0, w: w, h: h, four: map(FaceFrame.ref4), seven: map(FaceFrame.ref7), lips: lips)
        for a in [MouthAlignment.fourPoint, .sevenPoint] {
            let clip = try XCTUnwrap(FaceTrack(frames: Array(repeating: f, count: 5), fps: 25).clip(a))
            XCTAssertEqual(clip.count, 5)
            // Linke Spalte des 88er-Ausschnitts: x = round(129.31) − 48 + 4 = 85 im Durchschnittsgesicht
            let row = 40 * 88
            XCTAssertEqual(Int(clip.gray[row]), 85, accuracy: 1, "\(a)")
            XCTAssertEqual(Int(clip.gray[row + 87]), 85 + 87, accuracy: 1, "\(a)")
        }
    }

    func testResampleTo25() {
        let clip = MouthClip(gray: Data((0..<30).flatMap { i in [UInt8](repeating: UInt8(i), count: 7744) }), count: 30, fps: 30)
        let r = clip.resampled(to: 25)
        XCTAssertEqual(r.count, 25)
        XCTAssertEqual(r.gray[0], 0)
        XCTAssertEqual(r.gray[24 * 7744], 29)
    }
}
