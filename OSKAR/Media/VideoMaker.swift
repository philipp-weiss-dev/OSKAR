#if os(macOS)
import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Schneidet Fotos und Videos zu einem Film – nur mit Bordmitteln (AVFoundation, Core Image), ohne fremde Programme.
/// Jedes Bild des Films wird einzeln zusammengesetzt: So gehen Hoch- und Querformat, HDR, Zeitlupe, Übergänge und Text durch denselben Weg.
struct VideoMaker {
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    enum Transition: Sendable {
        case none, crossfade, black
        /// Eingebauter oder selbst gebauter Übergang aus `VideoEffect`.
        case custom(VideoEffect)
        var isCut: Bool { if case .none = self { return true }; return false }
    }
    enum Effect: String { case none, bw, sepia, warm, cold, vintage, vivid }
    enum Shape: String { case auto, landscape, portrait, square }

    struct Clip {
        var url: URL
        /// Nur Video: Anfang im Original. nil = Mitte, wenn nur ein Stück gebraucht wird.
        var start: Double?
        var end: Double?
        /// Länge im fertigen Film.
        var seconds: Double?
        var speed = 1.0
        var text: String?
        var effect: Effect?
        var look: VideoEffect?
        /// Übergang vom vorigen Clip in diesen. nil = wie im ganzen Film.
        var transition: Transition?
    }

    var clips: [Clip]
    /// Länge je Clip, wenn er keine eigene hat. nil = Fotos 1,5 s, Videos ganz.
    var seconds: Double?
    var transition = Transition.none
    /// Dauer eines Übergangs. nil = 0,5 s, bei gestalteten Übergängen 0,8 s.
    var transitionSeconds: Double?
    var effect = Effect.none
    var look: VideoEffect?
    var shape = Shape.auto
    var zoom = false
    var title: String?
    var music: URL?
    /// Ton der Videos behalten. nil = ja, außer es läuft Musik.
    var sound: Bool?
    var uhd = false

    struct Outcome { var seconds: Double; var size: CGSize; var used: Int; var skipped: [String]; var hasSound: Bool }

    static let fps = 30
    static let imageTypes: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tiff", "tif", "gif", "webp", "bmp", "dng", "avif"]
    static let movieTypes: Set<String> = ["mov", "mp4", "m4v", "3gp", "avi", "mpg", "mpeg"]

    // MARK: Ablauf

    func render(to out: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Outcome {
        var shots: [Shot] = [], skipped: [String] = []
        for c in clips {
            try Task.checkCancellation()
            do { shots.append(try await prepare(c)) } catch let e as Problem { skipped.append("\(c.url.lastPathComponent): \(e.localizedDescription)") }
        }
        guard !shots.isEmpty else { throw Problem("Keine der Aufnahmen ließ sich verwenden. " + skipped.joined(separator: "; ")) }

        // Übergänge brauchen Platz in beiden Nachbarn
        for i in shots.indices.dropFirst() {
            let kind = shots[i].clip.transition ?? transition
            guard !kind.isCut else { continue }
            var standard = 0.5
            if case .custom = kind { standard = 0.8 }
            shots[i].blend = min(max(transitionSeconds ?? standard, 0.1), 5, min(shots[i - 1].length, shots[i].length) * 0.45)
        }
        // Genau weiterrechnen und erst die Grenzen auf ganze Bilder legen: So bleiben Bild, Ton und Takt auch über viele Clips zusammen
        func snap(_ x: Double) -> Double { (x * Double(Self.fps)).rounded() / Double(Self.fps) }
        var t = 0.0
        for i in shots.indices {
            let after = i + 1 < shots.count ? shots[i + 1].blend : 0
            // Fotos bleiben um den Übergang länger stehen: So kommt alle „seconds“ ein neues Bild, auch im Takt einer Musik
            let whole = shots[i].length + (shots[i].movie == nil ? after : 0)
            shots[i].at = snap(t)
            shots[i].length = max(1 / Double(Self.fps), snap(t + whole) - shots[i].at)
            t += whole - after
        }
        let total = shots.last!.at + shots.last!.length
        guard total <= 3600 else { throw Problem("Das gäbe einen Film von \(Int(total / 60)) Minuten. Höchstens 60 gehen – nimm weniger oder kürzere Clips.") }

        let size = canvas(shots)
        try? FileManager.default.removeItem(at: out)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let pixels = Double(size.width * size.height)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: uhd ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(pixels * (uhd ? 4 : 7)), AVVideoExpectedSourceFrameRateKey: Self.fps],
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        writer.add(video)

        let mix = try await soundtrack(shots, total: total)
        var audio: AVAssetWriterInput?
        if mix != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVEncoderBitRateKey: 192_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input); audio = input
        }

        guard writer.startWriting() else { throw writer.error ?? Problem("Der Film ließ sich nicht anlegen.") }
        writer.startSession(atSourceTime: .zero)
        do {
            let list = shots
            // Bild und Ton gleichzeitig: Der Schreiber wartet sonst auf die Spur, die zurückliegt
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await draw(list, size: size, total: total, into: adaptor, writer: writer, progress: progress) }
                if let mix, let audio { group.addTask { try await Self.pump(mix, into: audio, writer: writer) } }
                try await group.waitForAll()
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Problem("Der Film ließ sich nicht fertigstellen.") }

        // Nachsehen statt glauben: Ist der Film so lang wie geplant?
        let made = AVURLAsset(url: out)
        let length = try await made.load(.duration).seconds
        guard try await !made.loadTracks(withMediaType: .video).isEmpty, abs(length - total) < 0.5 else {
            try? FileManager.default.removeItem(at: out)
            throw Problem("Der fertige Film ist unvollständig (\(length) statt \(total) s).")
        }
        return Outcome(seconds: length, size: size, used: shots.count, skipped: skipped, hasSound: mix != nil)
    }

    // MARK: Quellen

    fileprivate struct Shot: @unchecked Sendable {
        var clip: Clip
        /// Aufrechte Größe des Originals.
        var size: CGSize
        var movie: Movie?
        /// Länge im Film und Beginn darin.
        var length: Double
        var at = 0.0
        /// Anfang im Original.
        var from = 0.0
        /// So lange überlappt er mit dem vorigen Clip.
        var blend = 0.0
    }
    fileprivate struct Movie {
        let asset: AVURLAsset, track: AVAssetTrack, sound: AVAssetTrack?
        let transform: CGAffineTransform, rate: Double
    }

    private func prepare(_ c: Clip) async throws -> Shot {
        guard FileManager.default.isReadableFile(atPath: c.url.path) else { throw Problem("nicht gefunden") }
        let ext = c.url.pathExtension.lowercased()
        if Self.imageTypes.contains(ext) {
            guard let src = CGImageSourceCreateWithURL(c.url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { throw Problem("kein lesbares Bild") }
            let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            return Shot(clip: c, size: turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h), movie: nil, length: min(max(c.seconds ?? seconds ?? 1.5, 0.1), 600))
        }
        let asset = AVURLAsset(url: c.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { throw Problem("weder Foto noch lesbares Video") }
        let (natural, pref, rate, range) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
        let whole = range.duration.seconds
        guard whole > 0.05, try await track.load(.isDecodable) else { throw Problem("Video lässt sich nicht lesen") }
        // iPhone-Videos haben eine zweite, räumliche Tonspur, die nicht jedes System lesen kann
        var sound: AVAssetTrack?
        for s in (try? await asset.loadTracks(withMediaType: .audio)) ?? [] where (try? await s.load(.isDecodable)) == true { sound = s; break }

        let speed = min(max(c.speed, 0.1), 20)
        var clip = c; clip.speed = speed
        let first = c.start.map { min(max($0, 0), whole) }
        let stop = min(c.end ?? whole, whole)
        let wish = c.seconds.map { $0 * speed } ?? (c.end == nil ? seconds.map { $0 * speed } : nil)
        let available = stop - (first ?? 0)
        guard available > 0.03 else { throw Problem("der gewünschte Ausschnitt liegt außerhalb (Video ist \(String(format: "%.1f", whole)) s lang)") }
        let take = min(wish ?? available, available)
        // Nur ein Stück gewünscht, aber nicht welches: die Mitte zeigt meist mehr als das Ansetzen der Kamera
        let from = first ?? (stop - take) / 2
        let box = CGRect(origin: .zero, size: natural).applying(pref)
        return Shot(clip: clip, size: box.size, movie: Movie(asset: asset, track: track, sound: sound, transform: pref.concatenating(.init(translationX: -box.minX, y: -box.minY)), rate: Double(rate)),
                    length: take / speed, from: range.start.seconds + from)
    }

    private func canvas(_ shots: [Shot]) -> CGSize {
        let long: CGFloat = uhd ? 3840 : 1920, short: CGFloat = uhd ? 2160 : 1080
        switch shape {
        case .landscape: return CGSize(width: long, height: short)
        case .portrait: return CGSize(width: short, height: long)
        case .square: return CGSize(width: short, height: short)
        case .auto:
            let upright = shots.filter { $0.size.height > $0.size.width }.count
            return upright * 2 > shots.count ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
        }
    }

    // MARK: Bild

    private func draw(_ shots: [Shot], size: CGSize, total: Double, into adaptor: AVAssetWriterInputPixelBufferAdaptor,
                      writer: AVAssetWriter, progress: @Sendable (Double) -> Void) async throws {
        let space = CGColorSpace(name: CGColorSpace.itur_709)!
        let context = CIContext(options: [.cacheIntermediates: false])
        let frames = Int((total * Double(Self.fps)).rounded())
        var open: [Int: Source] = [:]
        // Jeder Effekt wird einmal übersetzt und dann für alle Bilder benutzt
        var runners: [String: EffectRunner] = [:]
        func runner(_ e: VideoEffect) throws -> EffectRunner {
            if let r = runners[e.kind.rawValue + e.name] { return r }
            let r = try EffectRunner(e); runners[e.kind.rawValue + e.name] = r; return r
        }
        let opening = title.flatMap { Self.lettering($0, size: size, big: true) }
        for f in 0..<frames {
            try Task.checkCancellation()
            let t = Double(f) / Double(Self.fps)
            // Höchstens zwei Clips gleichzeitig (während einer Überblendung)
            let active = shots.indices.filter { t >= shots[$0].at - 1e-6 && t < shots[$0].at + shots[$0].length - 1e-6 }
            for i in open.keys where !active.contains(i) { open[i]?.close(); open[i] = nil }
            for i in active where open[i] == nil { 
                let c = shots[i].clip, mine = c.effect != nil || c.look != nil
                open[i] = try Source(shots[i], size: size, effect: mine ? c.effect ?? .none : effect, look: try (mine ? c.look : look).map(runner), zoom: zoom, context: context, space: space)
            }
            let buffer = try autoreleasepool { () -> CVPixelBuffer in
                guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Problem("Kein Bildspeicher.") }
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                guard let buffer = made else { throw Problem("Kein Bildspeicher.") }
                let frame = CGRect(origin: .zero, size: size)
                var image = CIImage(color: .black).cropped(to: frame)
                if let a = active.first, let one = try open[a]?.image(at: t - shots[a].at) {
                    image = one
                    if active.count > 1, let b = active.last, let two = try open[b]?.image(at: t - shots[b].at) {
                        let p = min(max((t - shots[b].at) / max(shots[b].blend, 0.001), 0), 1)
                        switch shots[b].clip.transition ?? transition {
                        case .none: image = two
                        case .crossfade: image = Self.dissolve(one, two, p)
                        case .black: image = p < 0.5 ? Self.dim(one, 1 - 2 * p) : Self.dim(two, 2 * p - 1)
                        case .custom(let e): image = try runner(e).apply(one, two, size: size, progress: p, time: t, context: context)
                        }
                    }
                }
                if let opening, t < 2.5 { image = Self.faded(opening, min(1, t / 0.3, (2.5 - t) / 0.4)).composited(over: image) }
                context.render(image.cropped(to: frame), to: buffer, bounds: frame, colorSpace: space)
                CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
                return buffer
            }
            while !adaptor.assetWriterInput.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw writer.error ?? Problem("Schreiben abgebrochen.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(f), timescale: Int32(Self.fps))) else {
                throw writer.error ?? Problem("Schreiben abgebrochen.")
            }
            if f % Self.fps == 0 { progress(Double(f) / Double(frames)) }
        }
        open.values.forEach { $0.close() }
        adaptor.assetWriterInput.markAsFinished()
    }

    private static func dissolve(_ a: CIImage, _ b: CIImage, _ p: Double) -> CIImage {
        let f = CIFilter.dissolveTransition()
        f.inputImage = a; f.targetImage = b; f.time = Float(p)
        return f.outputImage ?? b
    }
    private static func dim(_ i: CIImage, _ x: Double) -> CIImage {
        let f = CIFilter.colorMatrix(), v = CGFloat(x)
        f.inputImage = i
        f.rVector = CIVector(x: v, y: 0, z: 0, w: 0); f.gVector = CIVector(x: 0, y: v, z: 0, w: 0); f.bVector = CIVector(x: 0, y: 0, z: v, w: 0)
        return f.outputImage ?? i
    }
    private static func faded(_ i: CIImage, _ x: Double) -> CIImage {
        let f = CIFilter.colorMatrix(), v = CGFloat(min(max(x, 0), 1))
        f.inputImage = i
        // Vorab multiplizierte Farben: alle Kanäle gleich abschwächen
        f.rVector = CIVector(x: 1, y: 0, z: 0, w: 0); f.gVector = CIVector(x: 0, y: 1, z: 0, w: 0); f.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: v)
        return f.outputImage ?? i
    }

    /// Text als Bild: weiß mit Schatten, im unteren Drittel (Titel: Mitte).
    static func lettering(_ raw: String, size: CGSize, big: Bool) -> CIImage? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let style = NSMutableParagraphStyle(); style.alignment = .center
        let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        let base = min(size.width, size.height)
        shadow.shadowBlurRadius = base * 0.014; shadow.shadowOffset = CGSize(width: 0, height: -base * 0.003)
        let wide = CGSize(width: size.width * 0.86, height: size.height * 0.6)
        var points = base * (big ? 0.095 : 0.055), drawn = NSAttributedString(), box = CGRect.zero
        repeat { // lange Texte kleiner setzen statt abschneiden
            drawn = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: points, weight: big ? .bold : .semibold), .foregroundColor: NSColor.white,
                                                                  .paragraphStyle: style, .shadow: shadow])
            box = drawn.boundingRect(with: CGSize(width: wide.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
            points *= 0.88
        } while (box.height > wide.height || box.width > wide.width) && points > 12
        let y = big ? (size.height - box.height) / 2 : size.height * 0.09
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        drawn.draw(with: CGRect(x: (size.width - wide.width) / 2, y: y, width: wide.width, height: ceil(box.height)), options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage().map { CIImage(cgImage: $0) }
    }

    // MARK: Ton

    private struct Mix: @unchecked Sendable { let reader: AVAssetReader; let output: AVAssetReaderAudioMixOutput }

    /// Originalton und Musik auf gemeinsame Spuren legen. nil = stummer Film.
    private func soundtrack(_ shots: [Shot], total: Double) async throws -> Mix? {
        let comp = AVMutableComposition()
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }
        var params: [AVMutableAudioMixInputParameters] = []
        if sound ?? (music == nil) {
            // Zwei Spuren im Wechsel, damit sich Nachbarn überlappen dürfen
            var lanes: [(AVMutableCompositionTrack, AVMutableAudioMixInputParameters)] = []
            for (i, s) in shots.enumerated() {
                guard let m = s.movie, let track = m.sound else { continue }
                while lanes.count < 2 {
                    guard let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Problem("Keine Tonspur.") }
                    lanes.append((t, AVMutableAudioMixInputParameters(track: t)))
                }
                let (lane, volume) = lanes[i % 2]
                let have = try await track.load(.timeRange)
                let range = CMTimeRange(start: time(s.from), duration: time(s.length * s.clip.speed)).intersection(have)
                guard range.duration.seconds > 0.02 else { continue }
                let at = time(s.at)
                do { try lane.insertTimeRange(range, of: track, at: at) } catch { continue } // lieber dieser Clip stumm als kein Film
                let length = min(s.length, range.duration.seconds / s.clip.speed)
                if s.clip.speed != 1 { lane.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: time(length)) }
                // Kurz ein- und ausblenden, sonst knackt jeder Schnitt
                let rise = min(max(s.blend, 0.03), length / 2), fade = min(max(i + 1 < shots.count ? shots[i + 1].blend : 0, 0.03), length / 2)
                volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: at, duration: time(rise)))
                volume.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: time(s.at + length - fade), duration: time(fade)))
            }
            params += lanes.map(\.1)
        }
        if let music {
            let asset = AVURLAsset(url: music, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first, try await track.load(.isDecodable),
                  let lane = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw Problem("„\(music.lastPathComponent)“ ist keine lesbare Musikdatei. Gekaufte oder gestreamte Musik (Spotify, Apple Music) ist geschützt und geht nicht.")
            }
            let have = try await track.load(.timeRange)
            guard have.duration.seconds > 0.5 else { throw Problem("„\(music.lastPathComponent)“ ist leer.") }
            var at = 0.0
            while at < total - 0.01 { // zu kurze Musik wiederholen
                let take = min(have.duration.seconds, total - at)
                try lane.insertTimeRange(CMTimeRange(start: have.start, duration: time(take)), of: track, at: time(at))
                at += take
            }
            let volume = AVMutableAudioMixInputParameters(track: lane), level: Float = sound == true ? 0.35 : 1, fade = min(1.5, total / 4)
            volume.setVolume(level, at: .zero)
            volume.setVolumeRamp(fromStartVolume: level, toEndVolume: 0, timeRange: CMTimeRange(start: time(total - fade), duration: time(fade)))
            params.append(volume)
        }
        let tracks = comp.tracks(withMediaType: .audio).filter { !$0.segments.isEmpty }
        guard !tracks.isEmpty else { return nil }
        let reader = try AVAssetReader(asset: comp)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        let m = AVMutableAudioMix(); m.inputParameters = params
        output.audioMix = m
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: time(total))
        return Mix(reader: reader, output: output)
    }

    private static func pump(_ mix: Mix, into input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        guard mix.reader.startReading() else { throw mix.reader.error ?? Problem("Der Ton ließ sich nicht lesen.") }
        defer { mix.reader.cancelReading() }
        while let sample = mix.output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw writer.error ?? Problem("Schreiben abgebrochen.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard input.append(sample) else { throw writer.error ?? Problem("Der Ton ließ sich nicht schreiben.") }
        }
        if mix.reader.status == .failed { throw mix.reader.error ?? Problem("Der Ton ließ sich nicht lesen.") }
        input.markAsFinished()
    }
}

/// Liefert zu jedem Zeitpunkt eines Clips das fertig eingepasste Bild.
private final class Source {
    private let shot: VideoMaker.Shot, size: CGSize, effect: VideoMaker.Effect, look: EffectRunner?, zoom: Bool, context: CIContext
    private let text: CIImage?
    /// Foto: einmal fertig gerechnet und dann wiederverwendet.
    private var still: CIImage?
    private var reader: AVAssetReader?, output: AVAssetReaderVideoCompositionOutput?
    private var current: CIImage?, next: (image: CIImage, time: Double)?

    init(_ s: VideoMaker.Shot, size: CGSize, effect: VideoMaker.Effect, look: EffectRunner?, zoom: Bool, context: CIContext, space: CGColorSpace) throws {
        shot = s; self.size = size; self.effect = effect; self.look = look; self.context = context; self.zoom = zoom && s.movie == nil
        text = s.clip.text.flatMap { VideoMaker.lettering($0, size: size, big: false) }
        if let m = s.movie { try open(m) } else {
            let long = max(size.width, size.height) * (self.zoom ? 1.3 : 1.05) * max(1, Self.aspect(s.size) / Self.aspect(size))
            guard let src = CGImageSourceCreateWithURL(s.clip.url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: Int(long)] as CFDictionary) else {
                throw VideoMaker.Problem("„\(s.clip.url.lastPathComponent)“ ließ sich nicht laden.")
            }
            let fitted = fit(CIImage(cgImage: cg))
            let frame = CGRect(origin: .zero, size: size)
            still = context.createCGImage(fitted, from: frame, format: .RGBA8, colorSpace: space).map { CIImage(cgImage: $0) } ?? fitted
        }
    }

    private static func aspect(_ s: CGSize) -> CGFloat { max(s.width, s.height) / max(1, min(s.width, s.height)) }

    func close() { reader?.cancelReading(); reader = nil; output = nil; current = nil; next = nil }

    func image(at t: Double) throws -> CIImage {
        let frame = CGRect(origin: .zero, size: size)
        var image: CIImage
        if let still {
            image = still
            if zoom {
                let k = 1 + 0.07 * CGFloat(t / max(shot.length, 0.1))
                image = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: frame.midX, y: frame.midY).scaledBy(x: k, y: k).translatedBy(x: -frame.midX, y: -frame.midY)).cropped(to: frame)
            }
        } else {
            image = fit(try movieFrame(shot.from + t * shot.clip.speed))
        }
        if let look { image = try look.apply(image, size: size, progress: min(t / max(shot.length, 0.1), 1), time: shot.at + t, context: context) }
        return (text?.composited(over: image) ?? image).cropped(to: frame)
    }

    // MARK: Video lesen

    private func open(_ m: VideoMaker.Movie) throws {
        // Schon beim Lesen auf Filmgröße bringen: 4K-Bilder in voller Größe wären viermal so teuer
        let k = min(1, max(size.width, size.height) / max(shot.size.width, shot.size.height))
        let even = CGSize(width: max(2, (shot.size.width * k / 2).rounded() * 2), height: max(2, (shot.size.height * k / 2).rounded() * 2))
        let comp = AVMutableVideoComposition()
        comp.renderSize = even
        // Zeitlupe nutzt alle Bilder der Aufnahme, sonst genügt die Bildrate des Films
        let rate = shot.clip.speed < 1 ? min(max(m.rate, 30), 240) : Double(VideoMaker.fps)
        comp.frameDuration = CMTime(value: 1, timescale: Int32(rate.rounded()))
        // HDR wird dabei auf normalen Umfang gebracht
        comp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        comp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        comp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: m.track)
        layer.setTransform(m.transform.concatenating(CGAffineTransform(scaleX: even.width / shot.size.width, y: even.height / shot.size.height)), at: .zero)
        let part = AVMutableVideoCompositionInstruction()
        part.timeRange = CMTimeRange(start: .zero, duration: .positiveInfinity)
        part.layerInstructions = [layer]
        comp.instructions = [part]
        let r = try AVAssetReader(asset: m.asset)
        let o = AVAssetReaderVideoCompositionOutput(videoTracks: [m.track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                           kCVPixelBufferMetalCompatibilityKey as String: true])
        o.videoComposition = comp
        o.alwaysCopiesSampleData = false
        r.add(o)
        r.timeRange = CMTimeRange(start: CMTime(seconds: shot.from, preferredTimescale: 90_000), duration: CMTime(seconds: shot.length * shot.clip.speed + 0.1, preferredTimescale: 90_000))
        guard r.startReading() else { throw r.error ?? VideoMaker.Problem("„\(shot.clip.url.lastPathComponent)“ ließ sich nicht lesen.") }
        reader = r; output = o
    }

    /// Das Bild, das zu dieser Zeit im Original zu sehen ist. Ist das Video zu Ende, bleibt das letzte stehen.
    private func movieFrame(_ t: Double) throws -> CIImage {
        while current == nil || (next?.time ?? .infinity) <= t + 0.001 {
            if let n = next { current = n.image; next = nil }
            guard let sample = output?.copyNextSampleBuffer() else {
                if let r = reader, r.status == .failed, current == nil { throw r.error ?? VideoMaker.Problem("„\(shot.clip.url.lastPathComponent)“ ließ sich nicht lesen.") }
                break
            }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let image = CIImage(cvPixelBuffer: buffer), time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if current == nil { current = image } else { next = (image, time) }
        }
        guard let current else { throw VideoMaker.Problem("„\(shot.clip.url.lastPathComponent)“ enthält an dieser Stelle kein Bild.") }
        return current
    }

    // MARK: Einpassen

    /// Passt das Seitenverhältnis fast, wird gefüllt. Sonst ganz zeigen, dahinter dasselbe Bild unscharf – nie schwarze Balken, nie abgeschnittene Köpfe.
    private func fit(_ raw: CIImage) -> CIImage {
        let frame = CGRect(origin: .zero, size: size)
        let i = tinted(raw.transformed(by: .init(translationX: -raw.extent.minX, y: -raw.extent.minY)))
        let w = i.extent.width, h = i.extent.height
        let fill = max(size.width / w, size.height / h), whole = min(size.width / w, size.height / h)
        func placed(_ x: CIImage, _ k: CGFloat) -> CIImage {
            x.transformed(by: CGAffineTransform(scaleX: k, y: k)).transformed(by: .init(translationX: (size.width - w * k) / 2, y: (size.height - h * k) / 2))
        }
        if fill / whole < 1.12 { return placed(i.clampedToExtent(), fill).cropped(to: frame) }
        // Klein weichzeichnen und hochziehen: sieht gleich aus und kostet fast nichts
        let small = placed(i.clampedToExtent(), fill).cropped(to: frame).transformed(by: .init(scaleX: 0.125, y: 0.125))
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: Double(min(size.width, size.height)) * 0.008)
            .transformed(by: .init(scaleX: 8, y: 8)).cropped(to: frame)
        // Abdunkeln über die Belichtung: Helligkeit abziehen ließe im linearen Farbraum die Schatten absaufen
        let dark = CIFilter.exposureAdjust(); dark.inputImage = soft.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.85]); dark.ev = -0.9
        return placed(i, whole).composited(over: dark.outputImage ?? soft).cropped(to: frame)
    }

    private func tinted(_ i: CIImage) -> CIImage {
        let out: CIImage?
        switch effect {
        case .none: return i
        case .bw: let f = CIFilter.photoEffectNoir(); f.inputImage = i; out = f.outputImage
        case .sepia: let f = CIFilter.sepiaTone(); f.inputImage = i; f.intensity = 0.8; out = f.outputImage
        case .vintage: let f = CIFilter.photoEffectTransfer(); f.inputImage = i; out = f.outputImage
        case .vivid: let f = CIFilter.colorControls(); f.inputImage = i; f.saturation = 1.35; f.contrast = 1.08; f.brightness = 0; out = f.outputImage
        case .warm, .cold:
            let f = CIFilter.temperatureAndTint(); f.inputImage = i
            f.neutral = CIVector(x: 6500, y: 0); f.targetNeutral = CIVector(x: effect == .warm ? 5000 : 8500, y: 0); out = f.outputImage
        }
        return out?.cropped(to: i.extent) ?? i
    }
}
#endif
