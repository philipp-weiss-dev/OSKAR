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
        effects()
        await tools(path, folder)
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
        for s in ["Sternübergänge wie ein Stern-Wipe kann mein Schnittwerkzeug nicht – da gibt es nur harte Schnitte, mehr ist nicht drin.", "Das kann ich leider nicht.",
                  "Ich kann keine Collagen bauen, das geht nicht.", "Dafür fehlt mir ein Werkzeug."] { check(OskarAgent.refuses(s), "Absage erkannt: \(s.prefix(40))") }
        for s in ["Fertig, der Film liegt in deinen Downloads.", "Das weiß ich nicht genau.", "Mit Antennen rund 330 Meter.", "Morgen regnet es nicht."] { check(!OskarAgent.refuses(s), "keine Absage: \(s.prefix(40))") }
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

    private static func effects() {
        for e in VideoEffect.builtIn {
            do { try EffectRunner(e).check(); check(true, "Effekt \(e.name)") } catch { check(false, "Effekt \(e.name): \(error.localizedDescription)") }
        }
        func make(_ n: String, _ k: VideoEffect.Kind, _ c: String) -> String { do { return try VideoEffect.make(name: n, kind: k, about: n, code: c) } catch { return "FEHLER " + error.localizedDescription } }
        check(make("Testblende", .transition, "const float weich = 0.1;\nfloat lauf(vec2 p) { return mod(p.x + p.y, 1.0); }\nvec4 transition(vec2 uv) { float e = progress*(1.0+2.0*weich)-weich; return mix(getToColor(uv), getFromColor(uv), smoothstep(e-weich, e+weich, lauf(uv*0.5))); }").contains("gebaut"), "eigener Übergang")
        check(make("Testschnee", .look, "vec4 look(vec2 uv) { float s = step(0.97, rnd(floor((uv + vec2(0.0, time*0.3))*60.0))); return vec4(mix(getColor(uv).rgb, vec3(1.0), s), 1.0); }").contains("gebaut"), "eigener Effekt")
        let wrong = make("kaputt", .transition, "vec4 transition(vec2 uv) {\n  return getFromColour(uv);\n}")
        check(wrong.contains("übersetzen") && wrong.contains("getFromColour") && wrong.contains(":2:"), "Fehlermeldung mit Zeile: \(wrong.prefix(160).replacingOccurrences(of: "\n", with: " ⏎ "))")
        check(make("springt", .transition, "vec4 transition(vec2 uv) { return getToColor(uv); }").contains("progress 0"), "springender Übergang wird abgelehnt")
        check(make("heimlich", .transition, "vec4 transition(vec2 uv) { return mix(getFromColor(uv), getToColor(uv), smoothstep(0.1, 0.9, progress)); }").contains("gewöhnliche Überblendung"), "bloße Überblendung wird nicht als Effekt verkauft")
        check(make("schwarz", .look, "vec4 look(vec2 uv) { return vec4(0.0); }").contains("schwarz"), "schwarzer Effekt wird abgelehnt")
        check(make("datei", .look, "#include \"/etc/passwd\"\nvec4 look(vec2 uv) { return getColor(uv); }").contains("nicht erlaubt"), "#include gesperrt")
        check(VideoEffect.find("kaputt", .transition) == nil && VideoEffect.find("testBLENDE", .transition) != nil, "nur Geprüftes gespeichert")
    }

    private static func tools(_ path: String, _ folder: URL) async {
        func own(_ j: JSON) async -> String { do { return try await OwnTools.run(j) } catch { return "FEHLER " + error.localizedDescription } }
        let swift = """
        import AppKit
        import CoreImage
        import AVFoundation
        let d = try JSONSerialization.jsonObject(with: Data(ProcessInfo.processInfo.environment["OSKAR_INPUT"]!.utf8)) as! [String: Any]
        let size = NSImage(contentsOfFile: d["bild"] as! String)!.size
        let c = CIContext(), i = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 50))
        try c.writePNGRepresentation(of: i, to: URL(fileURLWithPath: "rot.png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let netz = (try? await URLSession.shared.data(from: URL(string: "https://example.com")!)) != nil
        print("breit", size.width > 100, "netz", netz, "app", NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Chess.app")))
        """
        var t = Date()
        let one = await own(["action": "make", "name": "Testbild", "about": "Test", "code": .string(swift), "input": ["bild": .string(path + "/foto1.jpg")], "variant": ["bild": .string(path + "/foto2.jpg")]])
        check(one.contains("breit true netz false app false") && one.contains("rot.png") && FileManager.default.fileExists(atPath: folder.appendingPathComponent("rot.png").path),
              "eigenes Swift-Werkzeug (\(String(format: "%.1f", -t.timeIntervalSinceNow)) s): \(one.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ "))")
        t = Date()
        let again = await own(["action": "run", "name": "testbild", "input": ["bild": .string(path + "/foto2.jpg")]])
        check(again.contains("breit true"), "noch einmal benutzt (\(String(format: "%.1f", -t.timeIntervalSinceNow)) s)")
        let python = """
        import os, json, subprocess, signal
        zu = []
        def t(n, f):
            try: f()
            except Exception: zu.append(n)
        h = os.path.expanduser
        t("schreiben", lambda: open(h("~/Documents/oskar-test"), "w")); t("ssh", lambda: os.listdir(h("~/.ssh"))); t("library", lambda: os.listdir(h("~/Library/Messages")))
        t("script", lambda: subprocess.run(["/usr/bin/osascript", "-e", "1"], check=True)); t("kill", lambda: os.kill(os.getppid(), 0))
        print(json.loads(os.environ["OSKAR_INPUT"])["x"] * 2, zu, [k for k in os.environ if "KEY" in k or "OSKAR_FILES" in k])
        """
        let two = await own(["action": "make", "name": "Testrechnung", "language": "python", "code": .string(python), "once": true, "input": ["x": 21]])
        check(two.contains("42 ['schreiben', 'ssh', 'library', 'script', 'kill'] []"), "Python abgeschottet: \(two.prefix(260).replacingOccurrences(of: "\n", with: " ⏎ "))")
        let bad = await own(["action": "make", "name": "Testbild", "code": "let x: Int = \"a\" // OSKAR_INPUT bild", "input": ["bild": .string(path + "/foto1.jpg")]])
        check(bad.contains("übersetzen") && OwnTools.all.first { $0.name == "Testbild" }?.code == swift, "kaputter Code ersetzt das gute Werkzeug nicht")
        check(OwnTools.question(["action": "make", "name": "x", "code": "1", "full_access": true, "input": [:]]) != nil && OwnTools.question(["action": "run", "name": "Testbild"]) == nil, "voller Zugriff fragt, abgeschottet nicht")
        _ = await own(["action": "make", "name": "Testvoll", "language": "python", "code": "import os,json\nprint(json.loads(os.environ['OSKAR_INPUT'])['x'])", "full_access": true, "input": ["x": "a"], "variant": ["x": "b"]])
        check(OwnTools.question(["action": "run", "name": "testvoll", "full_access": false]) != nil, "gespeichertes Werkzeug mit vollem Zugriff fragt bei jedem Lauf")

        // Eine Fähigkeit statt eines Ergebnisses
        func py(_ body: String) -> JSON { .string("import os,json\nd=json.loads(os.environ['OSKAR_INPUT'])\n" + body) }
        let none = await own(["action": "make", "name": "Stern3D", "language": "python", "code": "print('stern')", "input": [:]])
        check(none.contains("keine Eingaben") && none.contains("once"), "ohne Eingaben nicht aufgehoben: \(none.prefix(90))")
        let once = await own(["action": "make", "name": "Stern3D", "once": true])
        check(once.contains("stern") && once.contains("nicht gespeichert") && !OwnTools.all.contains { $0.name == "Stern3D" }, "einmalig mit gemerktem Code")
        let fixed = await own(["action": "make", "name": "Remix", "language": "python", "code": py("p='/Downloads/Lied.mp3'\nprint(d['tempo'],p)"), "input": ["tempo": 1]])
        check(fixed.contains("fester Ort"), "fester Pfad im Code fällt auf: \(fixed.prefix(90))")
        let label = await own(["action": "make", "name": "Haus3D", "language": "python", "code": py("open(d['usdz'],'w').write('x')"), "input": ["usdz": "Neubau-Test.usdz"]])
        check(label.contains("nur, wie die Ergebnisdatei heißt"), "nur der Dateiname wählbar fällt auf: \(label.prefix(90))")
        let idle = await own(["action": "make", "name": "Blind", "language": "python", "code": py("print(1)"), "input": ["farbe": "rot"]])
        check(idle.contains("benutzt diese Felder") && idle.contains("farbe"), "wirkungsloses Feld fällt auf")
        let shape = py("for f in d['formen']: open(f+'.txt','w').write(d.get('farbe','gold'))\nprint('fertig',len(d['formen']))")
        let star = await own(["action": "make", "name": "Sternbau", "about": "Zacken", "language": "python", "code": py("assert d['zacken']<9\nprint(d['zacken'])"), "input": ["zacken": 5]])
        check(star.contains("variant fehlt"), "ohne zweiten Wunsch nicht aufgehoben")
        let sizes = await own(["action": "make", "name": "Sternbau", "input": ["zacken": 5], "variant": ["zacken": 9]])
        check(sizes.contains("nur in Zahlen"), "nur andere Zahlen fallen auf")
        let narrow = await own(["action": "make", "name": "Sternbau", "input": ["zacken": 5], "variant": ["zacken": 9]])
        check(narrow.contains("noch zu speziell") && !OwnTools.all.contains { $0.name == "Sternbau" }, "zweiter Wunsch wird wirklich ausprobiert: \(narrow.prefix(90))")
        let first = await own(["action": "make", "name": "Modellbauer", "about": "Erzeugt Modelle aus Formen mit Farbe", "language": "python", "code": shape, "input": ["formen": ["stern", "haus"]], "variant": ["formen": ["baum"], "farbe": "blau"]])
        check(first.contains("fertig 2") && OwnTools.all.first { $0.name == "Modellbauer" }?.examples?.count == 2 && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("baum.txt").path) && OwnTools.catalog.contains("[input: formen]"), "gespeichert mit Beispiel: \(first.prefix(90))")
        let named = await own(["action": "make", "name": "Zettelschreiber", "about": "Notizzettel mit Spruch", "language": "python", "code": py("open(d['out'],'w').write(d['spruch'])\nprint(d['out'])"), "input": ["out": "IMG_2570.MOV", "spruch": "hallo"], "variant": ["out": "b.txt", "spruch": "tschüss"]])
        check(named.hasPrefix("Werkzeug") && named.contains("\nIMG_2570.MOV"), "Ergebnisname bleibt ein Name: \(named.prefix(120))")
        let twin = await own(["action": "make", "name": "Hausmodelle", "about": "Erzeugt Modelle aus Formen für Häuser", "language": "python", "code": shape, "input": ["formen": ["haus"]]])
        check(twin.contains("Es gibt schon „Modellbauer“"), "Ähnliches wird erweitert statt verdoppelt: \(twin.prefix(90))")
        let apart = await own(["action": "make", "name": "Hausmodelle", "input": ["formen": ["haus"]], "variant": ["formen": ["turm"], "farbe": "rot"], "separate": true])
        check(apart.contains("dauerhaft gespeichert"), "bewusst getrennt, ohne den Code zu wiederholen")
        let worse = await own(["action": "make", "name": "Modellbauer", "language": "python", "code": py("print(d['teile'])"), "input": ["teile": 3]])
        check(worse.contains("kann etwas nicht mehr") && OwnTools.all.first { $0.name == "Modellbauer" }?.code == shape.string, "Rückschritt ersetzt nichts: \(worse.prefix(90))")
        let better = await own(["action": "make", "name": "Modellbauer", "about": "Erzeugt Modelle aus Formen", "language": "python", "code": py("for f in d['formen']: open(f+'.txt','w').write(d.get('farbe','gold')+str(d.get('glanz',0)))\nprint('fertig')"), "input": ["formen": ["auto"], "glanz": 2]])
        check(better.contains("frühere Eingaben funktionieren weiter") && OwnTools.all.first { $0.name == "Modellbauer" }?.examples?.count == 3, "Erweiterung bestanden: \(better.prefix(90))")
        _ = await own(["action": "make", "name": "Vollentwurf", "language": "python", "code": "print(1)", "full_access": true])
        check(OwnTools.question(["action": "make", "name": "Vollentwurf", "once": true])?.contains("print(1)") == true, "gemerkter Code mit vollem Zugriff fragt auch")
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
            ("fotos", ["clips": .array(fotos.map { .string($0.path) }), "seconds": 1, "transition": "crossfade", "zoom": true, "title": "Silvester in Karlsruhe", "format": "landscape"], n, false),
            ("schnitt", ["clips": [["source": v, "start": 2, "end": "0:05", "text": "Ein Schnitt mit längerer Einblendung, die umbrechen muss"]]], 3, true),
            ("tempo", ["clips": [["source": v, "start": 1, "seconds": 2, "speed": 0.5, "effect": "bw"], ["source": v, "start": 3, "seconds": 2, "speed": 2]], "transition": "black", "format": "square"], 3.5, true),
            ("stern", ["clips": .array(fotos.map { .string($0.path) }), "seconds": 1.5, "transition": "Stern", "effect": "sparkles"], 1.5 * n, false),
            ("sterne", ["clips": [["source": f, "seconds": 2], ["source": v, "seconds": 2, "transition": "Sternenübergang"], ["source": f, "seconds": 2, "transition": "Testblende"]], "effect": "Testschnee"], 6 - 0.8, true),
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
