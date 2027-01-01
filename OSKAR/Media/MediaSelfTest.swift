#if DEBUG && os(macOS)
import AVFoundation

/// Selbsttest (nur Debug) für Schnitt, Terminal und Pfadangaben, aufgerufen von `FilesSelfTest` (`OSKAR_FILES_MEDIA`).
@MainActor
enum MediaSelfTest {
    private static func check(_ ok: Bool, _ what: String) { print("[MEDIEN] \(ok ? "ok    " : "FALSCH") \(what)") }

    static func run(clips path: String, folder: URL) async {
        rules()
        await terminal()
        paths(path)
        await films(path, folder)
    }

    /// Was ohne Rückfrage laufen darf – im Zweifel muss gefragt werden.
    private static func rules() {
        for c in ["ls -la ~/Downloads", "ls | grep -i foto | head -5", "mdfind -name urlaub | wc -l", "which python3; sw_vers", "du -sh ~/Movies && df -h",
                  "find ~/Downloads -name '*.mov'", "sips -g pixelWidth bild.jpg"] {
            check(MacShell.onlyLooks(c), "liest nur: \(c)")
        }
        for c in ["rm a", "ls; rm a", "ls && rm a", "ls | xargs rm", "ls > a", "echo $(rm a)", "echo `rm a`", "ls & rm a", "find . -delete", "find . -exec rm {} ;",
                  "cat ~/.ssh/id_rsa", "ls | grep x .netrc", "ls | sort -o a", "ls\nrm a", "ls | tee a", "echo $SECRET", "sips -s format jpeg a", "python3 -c 1", "sudo ls", "",
                  "ls | head /etc/passwd", "X=1 ls", "ls |& rm a", "echo 'a; rm b'", "date 0101", "find . -fprintf a b"] {
            check(!MacShell.onlyLooks(c), "fragt: \(c.replacingOccurrences(of: "\n", with: "⏎"))")
        }
        for (s, blocked) in [("tell application \"Photos\" to export x", true), ("tell application \"Photos\" to activate", false), ("cd a && ffmpeg -i b", true),
                             ("ls /x/node_modules/y", true), ("tell application \"Mail\" to get subject", false), ("echo zuffmpegt", false)] {
            check((MediaTools.hint(for: s) != nil) == blocked, "\(blocked ? "umgeleitet" : "erlaubt"): \(s)")
        }
        for (s, v) in [("1:30", 90.0), ("12,5", 12.5), ("0:01:05", 65), ("7s", 7)] { check(MediaTools.seconds(s) == v, "Zeit \(s)") }
        check(Lessons.bypassesTool("Wenn ffmpeg fehlt, per mdfind nach einer Binärdatei suchen"), "alte Erfahrung wird verworfen")
    }

    private static func terminal() async {
        func shell(_ c: String, _ t: Double? = nil) async -> String {
            do { return try await MacShell.run(c, folder: nil, timeout: t) } catch { return "FEHLER " + error.localizedDescription }
        }
        check(await shell("printf 'a\\nb'; x=\"Ä ö\"; echo \"$x\"") == "a\nbÄ ö", "Anführungszeichen, Umbruch, Umlaut")
        check(await shell("ls /gibtsnicht").hasPrefix("FEHLER Exit"), "Fehler kommt an")
        check(await shell("ffprobe a").contains("Werkzeug video"), "ffmpeg fehlt → Hinweis")
        var t = Date()
        let late = await shell("echo teil; sleep 40 & sleep 40", 5)
        check(late.contains("abgebrochen") && late.contains("teil") && -t.timeIntervalSinceNow < 9, "Zeitlimit greift samt Kindprozessen (\(String(format: "%.1f", -t.timeIntervalSinceNow)) s)")
        t = Date()
        let job = Task { try await MacShell.run("sleep 40", folder: nil, timeout: nil) }
        try? await Task.sleep(for: .milliseconds(400)); job.cancel(); _ = try? await job.value
        check(-t.timeIntervalSinceNow < 4, "Abbrechen greift sofort")
        check((try? await MacScript.appleScript("do shell script \"printf 'a\\\\nb'\"")) == "a\nb", "AppleScript-Zeilen bleiben getrennt")
    }

    private static func paths(_ path: String) {
        let want = URL(fileURLWithPath: path).standardizedFileURL.path, downloads = NSHomeDirectory() + "/Downloads/"
        if path.hasPrefix(downloads) {
            let rest = String(path.dropFirst(downloads.count))
            for w in ["downloads/" + rest, "Downloads/" + rest, rest, "~/Downloads/" + rest] {
                check((try? MacFiles.root(w).standardizedFileURL.path) == want, "Ordner „\(w)“")
            }
        }
        check((try? MacFiles.root("downloads/gibtsnicht")) == nil && (try? MacFiles.root("../etc")) == nil, "Unbekannter Ordner wird gemeldet")
        check((try? MacFiles.target("/etc/x", standard: "downloads")) == nil && (try? MacFiles.target("~/.ssh/x", standard: "downloads")) == nil, "Gesperrte Zielorte")
    }

    private static func films(_ path: String, _ folder: URL) async {
        let all = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
        let fotos = all.filter { ["heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
        let filme = all.filter { VideoMaker.movieTypes.contains($0.pathExtension.lowercased()) }
        let clips = all.filter { VideoMaker.imageTypes.union(VideoMaker.movieTypes).contains($0.pathExtension.lowercased()) }.count
        guard let foto = fotos.first, let film = filme.first else { print("[MEDIEN] Ordner braucht Foto und Video"); return }
        let music = folder.appendingPathComponent("musik.aiff")
        _ = try? await MacShell.run("say -v Anna -o '\(music.path)' 'Das ist die Musik zum Testfilm.'", folder: nil, timeout: 30)
        let f = JSON.string(foto.path), v = JSON.string(film.path), n = Double(fotos.count)
        // Name, Auftrag, erwartete Länge, erwarteter Ton
        let cases: [(String, JSON, Double, Bool)] = [
            ("gemischt", ["clips": [.string(path)], "seconds": 1.5], 1.5 * Double(clips), true),
            ("fotos", ["clips": .array(fotos.map { .string($0.path) }), "seconds": 1, "transition": "crossfade", "zoom": true, "title": "Silvester in Karlsruhe", "format": "landscape"], n - 0.4 * (n - 1), false),
            ("schnitt", ["clips": [["source": v, "start": 2, "end": "0:05", "text": "Ein Schnitt mit längerer Einblendung, die umbrechen muss"]]], 3, true),
            ("tempo", ["clips": [["source": v, "start": 1, "seconds": 2, "speed": 0.5, "effect": "bw"], ["source": v, "start": 3, "seconds": 2, "speed": 2]], "transition": "black", "format": "square"], 3.5, true),
            ("musik", ["clips": [["source": f, "seconds": 3], ["source": v, "seconds": 3]], "music": .string(music.path), "effect": "warm"], 6, true),
            ("kaputt", ["clips": [["source": f, "seconds": 1], "/gibt/es/nicht.mov"]], 1, false),
        ]
        for (name, input, want, sound) in cases {
            guard case .object(var o) = input else { continue }
            let file = "test-\(name)-\(Int(Date().timeIntervalSince1970))"
            o["name"] = .string(file)
            let t = Date()
            do {
                let said = try await MediaTools.video(.object(o))
                let asset = AVURLAsset(url: folder.appendingPathComponent(file + ".mp4"))
                let got = try await asset.load(.duration).seconds, ton = try await !asset.loadTracks(withMediaType: .audio).isEmpty
                check(abs(got - want) < 0.15 && ton == sound && (name != "kaputt" || said.contains("Nicht dabei")),
                      "Film \(name): \(String(format: "%.2f", got)) s (soll \(want)), Ton \(ton), gerechnet in \(String(format: "%.1f", -t.timeIntervalSinceNow)) s")
            } catch { check(false, "Film \(name): \(error.localizedDescription)") }
        }
    }
}
#endif
