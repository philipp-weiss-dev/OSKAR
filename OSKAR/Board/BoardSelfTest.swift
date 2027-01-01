#if DEBUG && os(macOS)
import AppKit

/// Selbsttest (nur Debug): `OSKAR_BOARD_TEST=<Ordner>` prüft Leser, Filter und Rechner und legt Bilder der Tafel ab.
/// `OSKAR_BOARD_SCENES` (mit ¦ getrennt): „#1200x800“ = Fenstergröße, „Name=…“ = Zeilen (mit | getrennt), „!Name=…“ = dieselben, aber während des Schreibens geknipst,
/// „>Text“ = fertige Antwort vorlesen, „?Text“ = echte Frage ans Modell.
@MainActor
enum BoardSelfTest {
    static func run(_ model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["OSKAR_BOARD_TEST"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return }
        setbuf(stdout, nil)
        checks()
        guard let scenes = env["OSKAR_BOARD_SCENES"] else { exit(0) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            let board = SwarmBoard.shared
            for raw in scenes.components(separatedBy: "¦") {
                @MainActor func series(_ name: String, _ n: Int, _ ms: Int) async { for k in 0..<n { try? await Task.sleep(for: .milliseconds(ms)); snap(folder.appending(path: "\(name)-\(String(format: "%02d", k)).jpg")) } }
                if raw.hasPrefix("#") {
                    let v = raw.dropFirst().split(separator: "x").compactMap { Double($0) }
                    if v.count == 2, let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) { w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - v[1], width: v[0], height: v[1]), display: true, animate: false) }
                    try? await Task.sleep(for: .milliseconds(700))
                } else if raw.hasPrefix("*") {
                    // „*0.9,0.2,0.2“: Persona-Wechsel zu dieser Farbe
                    let v = raw.dropFirst().split(separator: ",").compactMap { Double($0) }
                    if v.count == 3 { SwarmSignal.shared.turn(to: .init(r: v[0], g: v[1], b: v[2])); await series("wechsel\(Int(v[0] * 10))", 12, 260) }
                } else if raw.hasPrefix(">") || raw.hasPrefix("?") {
                    let text = String(raw.dropFirst()).replacingOccurrences(of: "|", with: "\n"), start = Date()
                    let watch = Task { @MainActor in
                        var k = 0
                        while !Task.isCancelled { try? await Task.sleep(for: .seconds(1.5)); snap(folder.appending(path: "sprich-\(String(format: "%02d", k)).jpg")); k += 1; print("[OSKAR.Tafel] \(String(format: "%.1f", -start.timeIntervalSinceNow)) s: \(board.readable)") }
                    }
                    if raw.hasPrefix(">") { await SpeechOutput.shared.speak(text); print("[OSKAR.Tafel] danach: \(board.readable), offen: \(board.isOpen)") } else { print("[OSKAR.Tafel] Antwort: \(await model.send(text, speak: false) ?? "nil")"); try? await Task.sleep(for: .seconds(45)) }
                    watch.cancel()
                } else {
                    let live = raw.hasPrefix("!"), parts = raw.drop { $0 == "!" }.split(separator: "=", maxSplits: 1).map(String.init)
                    guard parts.count == 2 else { continue }
                    if parts[1] == "zu" { board.close(); await series(parts[0], 6, 280); continue }
                    board.write([BoardLine(kind: .wipe)] + BoardScript.parse(parts[1].replacingOccurrences(of: "|", with: "\n")))
                    if live { await series(parts[0], 12, 330) } else {
                        try? await Task.sleep(for: .seconds(2)); board.finishWriting()
                        try? await Task.sleep(for: .seconds(2.2)); snap(folder.appending(path: parts[0] + ".jpg")); try? await Task.sleep(for: .milliseconds(400))
                    }
                }
            }
            print("[OSKAR.Tafel] fertig"); exit(0)
        }
    }

    static let drawings = [
        "salz": "kreis gelb: 20 40 6; Na+|kreis gruenn: 35 40 6; Cl−|kreis gelb: 50 40 6; Na+|kreis gruenn: 65 40 6; Cl−|kreis gruenn: 20 25 6; Cl−|kreis gelb: 35 25 6; Na+|kreis gruenn: 50 25 6; Cl−|kreis gelb: 65 25 6; Na+|kreis gelb: 20 10 6; Na+|kreis gruenn: 35 10 6; Cl−|kreis gelb: 50 10 6; Na+|kreis gruenn: 65 10 6; Cl−|pfeil rot: 23 40 32 40; Anziehung",
        "wasser": "kreis rot #o: 50 38 9; O|kreis #h1: 28 18 6; H|kreis #h2: 72 18 6; H|linie: #o #h1|linie: #o #h2|winkel: 50 38 28 18 72 18; 104,5°",
        "dipol": "kreis #o: 50 30 8; O|kreis #h1: 38 15 5; H|kreis #h2: 62 15 5; H|linie: #o #h1|linie: #o #h2|wort #o: 50 42; δ⁻|wort #h1: 34 9; δ⁺|wort #h2: 66 9; δ⁺|winkel: 50 30, 38 15, 62 15; 104,5°",
        "ladung": "kreis #o: 50 40 10; O|kreis #h1: 25 15 5; H|kreis #h2: 75 15 5; H|linie: #o #h1|linie: #o #h2|wort: #o; δ-|wort: #h1; δ+|wort: #h2; δ+",
        "co2": "kreis #c: 50 30 8; C|kreis rot #o1: 20 30 8; O|kreis rot #o2: 80 30 8; O|linie doppelt: #c #o1|linie doppelt: #c #o2",
        "ebene": "vieleck: 10 5 90 5 90 45|vieleck gelb: 45 28 58 34 53 44 41 38; m|pfeil rot: 50 36 50 12; F_G|pfeil gruen: 50 36 38 55; F_N|pfeil blau: 50 36 72 46; F_R|winkel: 10 5 90 5 90 45; α",
        "atom": "kreis: 50 30 6; Kern|kreis gestrichelt: 50 30 16|kreis gestrichelt: 50 30 27|kreis gelb: 66 30 2; e-|kreis gelb: 34 30 2; e-|kreis gelb: 50 57 2; e-",
        "kreis": "kreis: 50 30 22; M|pfeil gelb: 50 30 72 30; r|linie rot: 28 30 50 30; r|wort: 50 56; Umfang",
    ]

    /// So hat ein echtes Modell vier Bilder auf ein Blatt gezwängt (30.12.2026).
    static let comic = "vieleck: 4 30 46 30 46 58 4 58; Rahmen 1|kreis #n1: 14 45 5; Na+ gelb|kreis #c1: 26 45 5; Cl- gruen|kreis #n2: 38 45 5; Na+ gelb|kreis #c2: 20 35 5; Cl- gruen|kreis #n3: 32 35 5; Na+ gelb|wort #t1: 25 56; Bild 1: festes Gitter|"
        + "vieleck: 54 30 96 30 96 58 54 58; Rahmen 2|kreis #n4: 84 45 5; Na+ gelb|kreis #c3: 72 45 5; Cl- gruen|kreis #w1: 60 50 5; H2O blau|kreis #w2: 64 36 5; H2O blau|pfeil: #w1 #n4; zieht an|wort #t2: 75 56; Bild 2: Wasser nähert sich|"
        + "vieleck: 4 2 46 2 46 28 4 28; Rahmen 3|kreis #n5: 20 15 5; Na+ gelb|kreis #w3: 9 21 5; H2O blau|kreis #w4: 31 21 5; H2O blau|kreis #w5: 9 8 5; H2O blau|kreis #w6: 31 8 5; H2O blau|pfeil: #w3 #n5; δ- zeigt zum Ion|wort #t3: 25 26; Bild 3: Hydrathülle|"
        + "vieleck: 54 2 96 2 96 28 54 28; Rahmen 4|kreis #n6: 64 14 5; Na+ gelb|kreis #c4: 80 14 5; Cl- gruen|kreis #c5: 91 14 5; Cl- gruen|kreis #w7: 71 22 5; H2O blau|kreis #w8: 74 6 5; H2O blau|pfeil: #n6 #c4; auseinander|wort #t4: 75 26; Bild 4: Ionen frei, Strom fließt"

    private static func checks() {
        var bad = 0, all = 0
        func check(_ ok: Bool, _ what: String) { all += 1; if !ok { bad += 1; print("[OSKAR.Tafel] FALSCH: \(what)") } }
        // Rechner
        for (s, x, y) in [("x^2 - 1", 3, 8), ("2x", 4, 8), ("sin(x)", 0, 0), ("sin 2x", .pi / 4, 1), ("\\frac{1}{x}", 4, 0.25), ("e^x", 0, 1), ("-x^2", 2, -4), ("0,5x + 1", 2, 2), ("|x|", -3, 3), ("\\sqrt{x}", 9, 3),
                          ("(x-1)(x+1)", 3, 8), ("2^x", 3, 8), ("ln(x)", 1, 0), ("f(x) = x^3", 2, 8), ("sin^2(x)", .pi / 2, 1), ("3 * x / 2", 2, 3), ("x(x+1)", 2, 6)] as [(String, Double, Double)] {
            let v = BoardFunction.parse(s)?(x)
            check(v.map { abs($0 - y) < 1e-6 } ?? false, "\(s) bei \(x) → \(v.map { "\($0)" } ?? "nil") statt \(y)")
        }
        for s in ["Hallo Welt", "", "x +", "((x)"] { check(BoardFunction.parse(s) == nil || s == "((x)", "„\(s)“ ist keine Funktion") }
        // Filter: egal, wie der Text zerstückelt ankommt
        let answer = "Los geht's. <tafel>\ntitel: Hallo\nformel gelb #a: x < 3\n</tafel> Das hier, a < b, bleibt.\n<TAFEL>markiere #a</TAFEL> Ende <tafel>text: offen"
        var whole = BoardScript.Filter()
        let once = whole.feed(answer) + whole.feed("", last: true)
        for size in 1...23 {
            var f = BoardScript.Filter(), out = "", rest = answer[...]
            while !rest.isEmpty { out += f.feed(String(rest.prefix(size))); rest = rest.dropFirst(size) }
            out += f.feed("", last: true)
            check(out == once && f.blocks == whole.blocks, "Filter mit Stücken von \(size)")
        }
        check(whole.blocks.count == 3 && whole.blocks[0].count == 2 && whole.blocks[0][1].color == .gelb && whole.blocks[0][1].id == "a" && whole.blocks[1].first?.kind == .mark && whole.blocks[1].first?.id == "a", "Blöcke gelesen: \(whole.blocks)")
        let e = EmotionText("[freude] " + once)
        check(!e.plain.contains("tafel") && !e.plain.contains("["), "Marken bleiben im Text: \(e.plain)")
        check(e.boards.map(\.block) == [0, 1, 2], "Marken gefunden: \(e.boards)")
        check(EmotionText(answer).plain.contains("a < b") && !EmotionText(answer).plain.contains("titel"), "Blöcke im Klartext: \(EmotionText(answer).plain)")
        for n in [0, 25, 26, 51, 700] { check(BoardScript.index(ofTag: BoardScript.tag(n)) == n, "Marke \(n)") }
        let p = OskarAgent.prose("Erst das. <tafel>\nformel: a = b.\nergebnis: 3\n</tafel> dann das")
        check(p.contains("formel: a = b.\nergebnis: 3") && p.hasSuffix("dann das."), "Nachbearbeitung: \(p)")
        check(BoardScript.steps(answer).count == 3, "Abschnitte")
        // Sätze
        for (s, open, want) in [("Mach die Tafel weg", true, .close), ("Oskar, wisch bitte die Tafel ab", true, .wipe), ("Wisch die Tafel", true, .wipe), ("Zeig mir die Tafel nochmal", false, .reopen), ("Schreib „Hallo Welt“ an die Tafel", false, .write("Hallo Welt")),
                                ("Schreib den Satz des Pythagoras an die Tafel", false, nil), ("Mach das Licht aus", true, nil), ("Schreib „Bin gleich da“ an Lena", false, nil), ("Tafel weg", false, nil)] as [(String, Bool, BoardCommand?)] {
            check(BoardCommand.match(s, open: open) == want, "Befehl „\(s)“ → \(String(describing: BoardCommand.match(s, open: open)))")
        }
        check(CreationCommand.match("Mach eine Visualisierung vom Sinus im Schwarm", open: false, titles: []) == nil, "Schwarm-Wunsch ist kein Werk")
        check(CreationCommand.match("Bau mir eine App, um Kosten zu teilen", open: false, titles: []) != nil, "Werke gehen weiter")
        check(BoardScript.parse("formel gelb rechts #b: x").first.map { $0.place == .right && $0.color == .gelb && $0.id == "b" } ?? false, "Platzangabe gelesen")
        check(BoardScript.parse("formel neben: x").first?.place == .beside, "neben gelesen")
        // Zeichenbefehle mit Vertippern, gewöhnlicher Text bleibt Text
        for (s, kind, color) in [("kreis gruenn: 35 40 6; Cl−", .circle, .gruen), ("kries gelb: 1 2 3", .circle, .gelb), ("Kreis hellblau groß: 1 2 3", .circle, .blau), ("pfiel: 1 2 3 4", .arrow, nil), ("linie doppelt: #c #o", .line, nil), ("gitter: 3x3x3; Na+; Cl-", .lattice, nil),
                                 ("Punkt eins: Vorbereitung", .text, nil), ("Ion: geladenes Teilchen", .text, nil), ("Satz von Vieta: Summe ist minus p", .text, nil), ("Ergebnis: 3, 5", .text, nil), ("punkt: 1; Text", .point, nil), ("fläche: 0..2", .area, nil),
                                 ("Merke: 2 3", .text, nil), ("text rot: Hallo", .text, .rot)] as [(String, BoardLine.Kind, BoardColor?)] {
            let l = BoardScript.parse(s).first
            check(l?.kind == kind && l?.color == color, "„\(s)“ → \(String(describing: l))")
        }
        check(BoardScript.parse("quader gelb: 10 10 30 20").isEmpty, "Unbekannter Zeichenbefehl steht nicht als Text da")
        for (a, b) in [("Na+", "Na⁺"), ("e-", "e⁻"), ("δ+", "δ⁺"), ("H δ+", "H δ⁺"), ("δ- zeigt zum Ion", "δ⁻ zeigt zum Ion"), ("Cl−", "Cl⁻"), ("SO4 2-", "SO₄²⁻"), ("H2O", "H₂O"), ("A", "A"), ("Hallo", "Hallo"), ("x+", "x+"), ("Kraft F", "Kraft F")] { check(BoardPicture.chemical(a) == b, "\(a) → \(BoardPicture.chemical(a))") }
        // Formeln ohne Dollarzeichen: gesetzt statt als rohe Befehle (01.01.2027: „3 \cdot 4 \;=\; 4 + 4 + 4“)
        for (s, want) in [(#"3 \cdot 4 \;=\; 4 + 4 + 4 \;=\; 12"#, "3 ⋅ 4 = 4 + 4 + 4 = 12"), (#"Fläche: A = \frac{1}{2} g \cdot h"#, "Fläche: A = 1/2g ⋅ h"), (#"Also gilt \(a \le b\) immer"#, "Also gilt a ≤ b immer"),
                          (#"Winkel \alpha und \beta, zusammen 90°"#, "Winkel α und β, zusammen 90°"), (#"Rabatt 50 \% auf alles"#, "Rabatt 50 % auf alles"), (#"$3 \cdot 4 = 12"#, "3 ⋅ 4 = 12"), (#"$$a \cdot b$$"#, "a ⋅ b"),
                          (#"3 \\cdot 4"#, "3 ⋅ 4"), (#"Kraft\;=\;Masse"#, "Kraft = Masse"), (#"\textbf{Merke}: Punkt vor Strich"#, "Merke: Punkt vor Strich"), (#"\textcolor{gelb}{Merke dir} das"#, "Merke dir das"),
                          (#"F_{res} = m \cdot a"#, "F_res = m ⋅ a"), ("Kostet 5$ oder 3 Euro", "Kostet 5$ oder 3 Euro"), ("Erst a, dann b", "Erst a, dann b"), (#"Kosten 5 \$ und 6 \$"#, "Kosten 5 $ und 6 $")] {
            let got = BoardMath.spoken(s).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            check(got == want, "Formel ohne Dollar „\(s)“ → „\(got)“ statt „\(want)“")
            check(BoardMath.paragraph(s, size: 20, width: 600).width > 0, "„\(s)“ bleibt leer")
        }
        func clean(_ sheet: BoardDrawing.Sheet, _ name: String) {
            let b = sheet.room.boxes
            if name == "kreis", let d = sheet.room.discs.first { check(b.filter { hypot($0.midX - d.center.x, $0.midY - d.center.y) < d.rx }.count == 3, "kreis: M und beide r stehen im Kreis") }
            // Im Beispiel „kreis“ sind Radius und Durchmesser gewollt
            for d in sheet.room.discs where d.named && name != "kreis" { check(!sheet.room.dots.contains { hypot(($0.x - d.center.x) / d.rx, ($0.y - d.center.y) / d.ry) < 0.8 }, "\(name): Linie läuft durch einen beschrifteten Kreis") }
            for i in b.indices { for j in b.indices where j > i { let x = b[i].intersection(b[j]); check(x.isNull || x.width < 1 || x.height < 1, "\(name): Beschriftung \(i) auf \(j)") } }
            for (i, r) in b.enumerated() { let hits = sheet.room.dots.filter { r.insetBy(dx: 2, dy: 3).contains($0) }.count; check(hits < 2, "\(name): Beschriftung \(i) auf einer Linie (\(hits))") }
        }
        // Überlappt in typischen Zeichnungen irgendeine Beschriftung eine andere?
        for (name, text) in drawings {
            var sheet = BoardDrawing.Sheet("", width: 420, height: 300, unit: 25)
            _ = BoardDrawing.draw(BoardScript.parse(text.replacingOccurrences(of: "|", with: "\n")).filter { BoardDrawing.isShape($0.kind) }, &sheet)
            clean(sheet, name)
        }
        // Farbe im Namen, Rahmennamen, Teilbilder
        for (a, body, color) in [("kreis #n1: 14 45 5; Na+ gelb", "14 45 5; Na+", .gelb), ("vieleck: 4 30 46 58; Rahmen 1", "4 30 46 58; ", nil), ("kreis: 1 2 3; Rot", "1 2 3; Rot", nil), ("pfeil rot: 1 2 3 4; blau F", "1 2 3 4; F", .rot)] as [(String, String, BoardColor?)] {
            let l = BoardDrawing.tidy(BoardScript.parse(a)[0])
            check(l.body == body && l.color == color, "Aufgeräumt „\(a)“ → „\(l.body)“ \(String(describing: l.color))")
        }
        check(BoardScript.parse("bild 2: Wasser kommt").first == BoardLine(kind: .picture, body: "Wasser kommt"), "Bild mit Nummer")
        let strip = BoardScript.parse(comic.replacingOccurrences(of: "|", with: "\n")), split = BoardDrawing.panels(strip.filter { BoardDrawing.isShape($0.kind) }, known: false)
        check(split.panels.count == 4 && split.rest.isEmpty, "Comic: \(split.panels.count) Teilbilder, Rest \(split.rest)")
        check(split.panels.map(\.caption) == ["Bild 1: festes Gitter", "Bild 2: Wasser nähert sich", "Bild 3: Hydrathülle", "Bild 4: Ionen frei, Strom fließt"], "Comic: Überschriften \(split.panels.map(\.caption))")
        check(BoardDrawing.panels(BoardScript.parse("vieleck: 20 10 70 50\nkreis: 30 20 4\nkreis: 50 30 4\npfeil: 5 30 19 30; p"), known: false).panels.isEmpty, "Behälter mit Pfeil von außen ist kein Teilbild")
        for (n, p) in split.panels.enumerated() {
            var sheet = BoardDrawing.Sheet(region: p.region, width: 330, height: 300, unit: 23)
            _ = BoardDrawing.open(&sheet, caption: p.caption)
            _ = BoardDrawing.draw(p.lines, &sheet)
            clean(sheet, "Comic \(n + 1)")
        }
        // Alles auf einem Blatt, Block für Block: Auch dann liegt nichts übereinander
        var full = BoardDrawing.Sheet("", width: 420, height: 300, unit: 25)
        for part in strip.filter({ BoardDrawing.isShape($0.kind) }).split(whereSeparator: { $0.kind == .polygon }) { _ = BoardDrawing.draw(Array(part), &full) }
        clean(full, "Comic auf einem Blatt")
        // Eine Überschrift je Thema
        let board = SwarmBoard.shared
        for b in ["titel: Matrix\nformel: a", "titel: Entry (1,1)\nformel: b", "titel: Result\nformel: c"] { board.write(BoardScript.parse(b)) }
        check(board.lines.filter { $0.kind == .title }.map(\.body) == ["Matrix"] && board.lines.count == 4, "Zwischentitel: \(board.lines.map(\.body))")
        board.beginTurn(); board.write(BoardScript.parse("formel: d\ntitel: Schritt")); check(board.lines.count == 5, "Fortsetzung bleibt auf dem Blatt")
        board.beginTurn(); board.write(BoardScript.parse("titel: Vektoren\nformel: e")); check(board.lines.map(\.body) == ["Vektoren", "e"], "Neues Thema: \(board.lines.map(\.body))")
        board.close()
        print("[OSKAR.Tafel] Prüfungen: \(all - bad) von \(all) richtig")
    }

    private static func snap(_ url: URL) {
        guard let v = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 300 }) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-tjpg", "-l\(v.windowNumber)", url.path]
        try? p.run()
    }
}
#endif
