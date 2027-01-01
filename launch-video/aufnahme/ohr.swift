// Nimmt den Ton des Macs auf, um Tanz und Musik später genau übereinanderzulegen (nur zum Messen, nicht für den Film).
// Aufruf: ohr <Ausgabe.f32> <Sekunden>   -> Mono, 48 kHz, Float32; meldet die Startzeit auf derselben Uhr wie die Kamera
import AppKit
import AVFoundation
import ScreenCaptureKit

final class Ohr: NSObject, SCStreamOutput {
    let datei: FileHandle; var da = false
    init(_ p: String) { FileManager.default.createFile(atPath: p, contents: nil); datei = FileHandle(forWritingAtPath: p)! }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard t == .audio else { return }
        if !da { da = true; print(String(format: "OHR %.4f", b.presentationTimeStamp.seconds)); fflush(stdout) }
        try? b.withAudioBufferList { l, _ in if let x = l.first, let d = x.mData { datei.write(Data(bytes: d, count: Int(x.mDataByteSize))) } }
    }
}
_ = NSApplication.shared
let a = CommandLine.arguments
let inhalt = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
let c = SCStreamConfiguration(); c.capturesAudio = true; c.sampleRate = 48000; c.channelCount = 1; c.width = 2; c.height = 2; c.minimumFrameInterval = CMTime(value: 1, timescale: 1)
let o = Ohr(a[1]); let s = SCStream(filter: SCContentFilter(display: inhalt.displays[0], excludingWindows: []), configuration: c, delegate: nil)
try s.addStreamOutput(o, type: .audio, sampleHandlerQueue: DispatchQueue(label: "ton"))
try await s.startCapture(); try await Task.sleep(for: .seconds(Double(a[2]) ?? 10)); try? await s.stopCapture()
