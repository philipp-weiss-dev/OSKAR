#if os(iOS)
import AVFoundation
import AVKit
import Combine
import SwiftUI

/// Bildschirmfüllende Kameraansicht des Fernauslösers. Bedienbar per Sprache, per Knopf und – wo das System
/// es anbietet – per Lautstärketasten, Kamerataste oder AirPods-Stiel (Kameraaufnahme-Ereignis).
struct CameraRemoteView: View {
    @State private var camera = CameraRemote.shared
    @State private var timerSeconds = 3
    @State private var now = Date()
    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RotatingCameraPreview(session: camera.session, position: camera.position)
                .ignoresSafeArea()
            if camera.flash { Color.white.ignoresSafeArea().transition(.opacity) }
            if let n = camera.countdown {
                Text("\(n)")
                    .font(.system(size: 160, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 12)
                    .contentTransition(.numericText(countsDown: true))
                    .accessibilityLabel("Selbstauslöser: noch \(n) Sekunden")
            }
            VStack(spacing: 0) {
                topBar
                Spacer()
                heardLine
                controls
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .animation(.easeOut(duration: 0.12), value: camera.flash)
        .animation(.easeOut(duration: 0.2), value: camera.countdown)
        .onReceive(tick) { now = $0 }
        .onCameraCaptureEvent { event in
            // Lautstärketaste, Kamerataste oder AirPods-Stiel: beim Loslassen auslösen (bzw. Video stoppen)
            guard event.phase == .ended, !camera.busy, camera.countdown == nil else { return }
            Task { _ = await camera.run(camera.isRecording ? .videoStop : .photo(nil)) }
        }
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack {
            Button {
                Task { _ = await camera.run(.close) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.4), in: Circle())
            }
            .accessibilityLabel("Kamera schließen")
            Spacer()
            if camera.isRecording, let since = camera.recordingSince {
                let s = max(0, Int(now.timeIntervalSince(since)))
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 9, height: 9)
                    Text(String(format: "%d:%02d", s / 60, s % 60)).monospacedDigit()
                }
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.45), in: Capsule())
            } else {
                listeningBadge
            }
            Spacer()
            Button {
                Task { _ = await camera.run(.switchCamera(nil)) }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.4), in: Circle())
            }
            .disabled(camera.isRecording || camera.busy)
            .accessibilityLabel("Kamera wechseln")
        }
        .foregroundStyle(.white)
        .padding(.top, 8)
    }

    private var listeningBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: camera.listening ? "waveform" : "mic.slash")
                .symbolEffect(.variableColor.iterative, isActive: camera.listening)
            Text(camera.listening ? "Hört zu" : "Pause")
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.black.opacity(0.45), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    /// Statuszeile oder zuletzt Gehörtes – zeigt, dass OSKAR mithört und was er verstanden hat.
    private var heardLine: some View {
        let text = camera.status.isEmpty ? (camera.heard.isEmpty ? "Sag „Foto“, „Selbstauslöser 5“, „Video“ oder „Stopp“" : "„\(camera.heard)“")
                                         : camera.status
        return Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(camera.status.hasPrefix("Fehler") ? Color(red: 1, green: 0.6, blue: 0.55) : .white)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.bottom, 18)
            .animation(.easeOut(duration: 0.2), value: text)
    }

    private var controls: some View {
        HStack(alignment: .center) {
            // Letztes Bild bzw. Video
            Group {
                if let img = camera.lastThumbnail {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.white.opacity(0.12)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.5), lineWidth: 1))
            .onTapGesture { if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) } }
            .accessibilityLabel("Letzte Aufnahme in Fotos öffnen")

            Spacer()

            // Auslöser
            Button {
                Task { _ = await camera.run(camera.isRecording ? .videoStop : .photo(nil)) }
            } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                    if camera.isRecording {
                        RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                    } else {
                        Circle().fill(.white).frame(width: 64, height: 64)
                    }
                }
            }
            .disabled(camera.busy || camera.countdown != nil)
            .accessibilityLabel(camera.isRecording ? "Video stoppen" : "Foto aufnehmen")

            Spacer()

            VStack(spacing: 10) {
                // Video starten
                Button {
                    Task { _ = await camera.run(.videoStart(nil)) }
                } label: {
                    Image(systemName: "video.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .disabled(camera.isRecording || camera.busy || camera.countdown != nil)
                .accessibilityLabel("Video starten")
                // Selbstauslöser (Antippen startet, gedrückt halten wählt die Dauer)
                Button {
                    if camera.countdown != nil { Task { _ = await camera.run(.videoStop) }; return }
                    Task { _ = await camera.run(.timer(seconds: timerSeconds, video: false, nil)) }
                } label: {
                    Text(camera.countdown != nil ? "✕" : "\(timerSeconds)s")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .contextMenu {
                    ForEach([3, 5, 10], id: \.self) { s in
                        Button("\(s) Sekunden") { timerSeconds = s }
                    }
                }
                .disabled(camera.isRecording || camera.busy)
                .accessibilityLabel(camera.countdown != nil ? "Selbstauslöser abbrechen" : "Selbstauslöser \(timerSeconds) Sekunden")
                .accessibilityHint("Gedrückt halten, um die Dauer zu wählen")
            }
            .foregroundStyle(.white)
        }
    }
}

/// Kameravorschau, die sich am Horizont ausrichtet (auch auf dem iPad im Querformat).
struct RotatingCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let position: AVCaptureDevice.Position

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ v: PreviewView, context: Context) { v.follow(position: position, session: session) }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        private var followed: AVCaptureDevice.Position?

        /// Drehung der Vorschau an das aktive Kameragerät koppeln (nach einem Kamerawechsel neu).
        func follow(position: AVCaptureDevice.Position, session: AVCaptureSession) {
            guard followed != position || coordinator == nil else { return }
            Task { @MainActor [weak self] in
                // Kurz warten, bis der Kamerawechsel in der Session angekommen ist
                try? await Task.sleep(for: .milliseconds(150))
                guard let self,
                      let device = session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
                        .first(where: { $0.hasMediaType(.video) }) else { return }
                followed = device.position
                let c = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
                coordinator = c
                apply(c.videoRotationAngleForHorizonLevelPreview)
                observation = c.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] c, _ in
                    let angle = c.videoRotationAngleForHorizonLevelPreview
                    Task { @MainActor in self?.apply(angle) }
                }
            }
        }

        private func apply(_ angle: CGFloat) {
            guard let conn = previewLayer.connection, conn.isVideoRotationAngleSupported(angle) else { return }
            conn.videoRotationAngle = angle
        }
    }
}
#endif
