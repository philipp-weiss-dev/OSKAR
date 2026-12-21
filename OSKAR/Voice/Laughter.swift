import AVFoundation
import Foundation

/// Lachen in der eigenen Stimme. Chatterbox Multilingual (Deutsch) kennt keine Lach-Tags – Chatterbox Turbo schon
/// ([laugh], [chuckle]). Turbo wird deshalb nur einmal benutzt, um mit der eigenen Stimmprobe ein paar kurze Lach-Clips
/// zu erzeugen; die liegen dann neben der Stimme und werden bei [lachen]/[schmunzeln] eingesetzt.
/// Der Download des Modells passiert nur auf ausdrücklichen Knopfdruck (Größe wird vorher angezeigt).
enum Laughter {
    enum Kind: String, CaseIterable, Sendable { case laugh, chuckle }

    /// [lachen] / [lacht] / [schmunzeln] / [schmunzelt] / [laugh] / [chuckle] im Text → Art des Lachens.
    static func tag(in text: String) -> Kind? {
        let t = text.lowercased()
        if t.range(of: #"\[(lachen|lacht|laugh|laughs)\]"#, options: .regularExpression) != nil { return .laugh }
        if t.range(of: #"\[(schmunzeln|schmunzelt|chuckle|chuckles|kichern|kichert)\]"#, options: .regularExpression) != nil { return .chuckle }
        return nil
    }

    #if os(macOS)
    static func folder(for v: CloneVoice) -> URL {
        v.file.deletingLastPathComponent().appendingPathComponent("\(v.id)-lachen", isDirectory: true)
    }

    static func clips(for v: CloneVoice, kind: Kind? = nil) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder(for: v), includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "wav" && (kind == nil || $0.lastPathComponent.hasPrefix(kind!.rawValue)) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
    static func removeAll(for v: CloneVoice) { try? FileManager.default.removeItem(at: folder(for: v)) }

    @MainActor private static var lastPick: [String: URL] = [:]

    /// Ein Clip dieser Art (nie zweimal derselbe hintereinander), im Wiedergabeformat und etwa so laut wie die Rede.
    @MainActor static func buffer(_ kind: Kind, voice v: CloneVoice) -> AVAudioPCMBuffer? {
        var list = clips(for: v, kind: kind)
        if list.isEmpty { list = clips(for: v) }
        guard !list.isEmpty else { return nil }
        let options = list.count > 1 ? list.filter { $0 != lastPick[v.id] } : list
        guard let url = options.randomElement(), let file = try? AVAudioFile(forReading: url),
              let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: src)) != nil else { return nil }
        lastPick[v.id] = url
        return SpeechOutput.convertNonisolated(src, to: SpeechOutput.playFormat)
    }

    /// Lachen vor die Rede setzen (Lachen, kurze Lücke, dann der Satz).
    static func prepend(_ laugh: AVAudioPCMBuffer, to speech: AVAudioPCMBuffer) -> (AVAudioPCMBuffer, Double)? {
        guard let s = speech.floatChannelData?[0], let l = laugh.floatChannelData?[0],
              laugh.format.sampleRate == speech.format.sampleRate else { return nil }
        let n = Int(speech.frameLength), m = Int(laugh.frameLength), gap = Int(speech.format.sampleRate * 0.12)
        guard let out = AVAudioPCMBuffer(pcmFormat: speech.format, frameCapacity: AVAudioFrameCount(m + gap + n)),
              let d = out.floatChannelData?[0] else { return nil }
        // Lachen etwas leiser als die Rede (−3 dB) – soll mitschwingen, nicht dröhnen
        for i in 0..<m { d[i] = l[i] * 0.7 }
        for i in m..<(m + gap) { d[i] = 0 }
        for i in 0..<n { d[m + gap + i] = s[i] }
        out.frameLength = AVAudioFrameCount(m + gap + n)
        return (out, Double(m + gap) / speech.format.sampleRate)
    }

    // MARK: Erzeugen (Turbo, einmalig)

    /// Downloadgröße des Turbo-Modells in Bytes (nur Abfrage, lädt nichts). 0 = schon vorhanden.
    @MainActor static func downloadSize() async throws -> Int64 {
        let out = try await run(["size"])
        guard let n = Int64(out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last ?? "") else {
            throw err("Größe unbekannt: \(out.suffix(200))")
        }
        return n
    }

    /// Lädt Turbo (falls nötig) und erzeugt Lach-Clips aus der Stimmprobe. Danach optional das Modell wieder löschen.
    @MainActor static func generate(for v: CloneVoice, removeModelAfter: Bool) async throws -> Int {
        let dir = folder(for: v)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try await run(["make", v.file.path, dir.path])
        if removeModelAfter { _ = try? await run(["purge"]) }
        return clips(for: v).count
    }

    /// Turbo-Modell aus dem Zwischenspeicher löschen (Platz freigeben; Clips bleiben).
    @MainActor static func purgeModel() async { _ = try? await run(["purge"]) }

    private static func err(_ s: String) -> NSError { NSError(domain: "Lachen", code: 1, userInfo: [NSLocalizedDescriptionKey: s]) }

    @MainActor private static func run(_ args: [String]) async throws -> String {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("oskar-laughter.py")
        try Self.script.write(to: script, atomically: true, encoding: .utf8)
        let python = CloneVoiceServer.python
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw err("Stimm-Server ist nicht installiert.") }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = python
            p.arguments = ["-I", script.path] + args
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8) ?? ""
                if proc.terminationStatus == 0 { cont.resume(returning: out) }
                else { cont.resume(throwing: err(String(out.suffix(400)))) }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    private static let script = #"""
import os, sys
REPO = "ResembleAI/chatterbox-turbo"
PATTERNS = (".safetensors", ".json", ".txt", ".pt", ".model")

def size():
    from huggingface_hub import HfApi, scan_cache_dir
    try:
        for repo in scan_cache_dir().repos:
            if repo.repo_id == REPO and repo.size_on_disk > 500_000_000:
                print(0); return
    except Exception:
        pass
    info = HfApi().model_info(REPO, files_metadata=True)
    print(sum((s.size or 0) for s in info.siblings if s.rfilename.endswith(PATTERNS)))

def purge():
    from huggingface_hub import scan_cache_dir
    cache = scan_cache_dir()
    revs = [r.commit_hash for repo in cache.repos if repo.repo_id == REPO for r in repo.revisions]
    if revs:
        cache.delete_revisions(*revs).execute()
    print("ok")

def make(ref, out):
    import wave
    import numpy as np
    from mlx_audio.tts.models.chatterbox_turbo import ChatterboxTurboTTS
    model = ChatterboxTurboTTS.from_pretrained()
    sr = model.sample_rate
    prompts = [("laugh", "[laugh]"), ("laugh", "Ha [laugh]"), ("laugh", "[laugh] oh."),
               ("chuckle", "[chuckle]"), ("chuckle", "Hm [chuckle]"), ("chuckle", "[chuckle] mhm.")]
    n = 0
    for i, (kind, text) in enumerate(prompts):
        try:
            audio = np.concatenate([np.array(r.audio) for r in model.generate(text, ref_audio=ref, temperature=0.9)])
        except Exception as e:
            print(f"skip {text}: {e}", file=sys.stderr); continue
        # Stille vorn und hinten weg, höchstens 1,8 s, weich ein- und ausblenden
        a = np.abs(audio); thr = max(1e-4, a.max() * 0.04)
        idx = np.where(a > thr)[0]
        if len(idx) == 0: continue
        audio = audio[max(0, idx[0] - int(0.02 * sr)): idx[-1] + int(0.08 * sr)][: int(1.8 * sr)]
        f = min(len(audio) // 4, int(0.03 * sr))
        if f > 0:
            audio[:f] *= np.linspace(0, 1, f); audio[-f:] *= np.linspace(1, 0, f)
        pcm = (np.clip(audio, -1, 1) * 32767).astype(np.int16)
        with wave.open(os.path.join(out, f"{kind}-{i}.wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes())
        n += 1
    print(n)

cmd = sys.argv[1]
if cmd == "size": size()
elif cmd == "purge": purge()
elif cmd == "make": make(sys.argv[2], sys.argv[3])
"""#
    #endif
}
