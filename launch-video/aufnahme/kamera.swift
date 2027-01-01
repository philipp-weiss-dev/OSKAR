// Nimmt genau ein Fenster verlustarm mit 60 fps auf – ohne Mauszeiger, ohne Ton, ohne andere Fenster.
// Aufruf: kamera <Fensternummer> <Ausgabe.mov> <Sekunden>   (Strg-C beendet früher)
import AppKit
import AVFoundation
import ScreenCaptureKit

final class Kamera: NSObject, SCStreamOutput, SCStreamDelegate {
    let w: AVAssetWriter, i: AVAssetWriterInput; var start: CMTime?, n = 0
    init(_ url: URL, _ b: Int, _ h: Int) throws {
        try? FileManager.default.removeItem(at: url)
        w = try AVAssetWriter(outputURL: url, fileType: .mov)
        i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: b, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.92, AVVideoExpectedSourceFrameRateKey: 60]])
        i.expectsMediaDataInRealTime = true; w.add(i); w.startWriting()
    }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard t == .screen, let a = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let r = a[.status] as? Int, r == SCFrameStatus.complete.rawValue else { return }
        let z = b.presentationTimeStamp
        if start == nil { start = z; w.startSession(atSourceTime: z); print(String(format: "KAMERA %.3f", z.seconds)); fflush(stdout) }
        if i.isReadyForMoreMediaData { i.append(b); n += 1 }
    }
    func stream(_ s: SCStream, didStopWithError e: Error) { print("KAMERA Fehler \(e)") }
}
_ = NSApplication.shared
let a = CommandLine.arguments
let inhalt = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
guard let f = inhalt.windows.first(where: { $0.windowID == UInt32(a[1]) }) else { print("Fenster fehlt"); exit(1) }
let c = SCStreamConfiguration()
c.width = Int(f.frame.width * 2); c.height = Int(f.frame.height * 2); c.minimumFrameInterval = .zero /* 1/60 würde jedes 20. Bild verschlucken */
c.showsCursor = false; c.ignoreShadowsSingleWindow = true; c.queueDepth = 8; c.colorSpaceName = CGColorSpace.sRGB; c.captureResolution = .best
let k = try Kamera(URL(fileURLWithPath: a[2]), c.width, c.height)
let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: f), configuration: c, delegate: k)
let q = DispatchQueue(label: "bilder"); try s.addStreamOutput(k, type: .screen, sampleHandlerQueue: q)
try await s.startCapture()
signal(SIGINT, SIG_IGN); let stopp = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
await withCheckedContinuation { (d: CheckedContinuation<Void, Never>) in
    var fertig = false; let sperre = NSLock()
    func aus() { sperre.lock(); defer { sperre.unlock() }; if !fertig { fertig = true; d.resume() } }
    stopp.setEventHandler { aus() }; stopp.resume()
    DispatchQueue.global().asyncAfter(deadline: .now() + (Double(a[3]) ?? 10)) { aus() }
}
try? await s.stopCapture(); k.i.markAsFinished(); await k.w.finishWriting()
print("KAMERA Bilder \(k.n) \(c.width)x\(c.height)")
