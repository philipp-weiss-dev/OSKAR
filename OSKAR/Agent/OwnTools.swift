#if os(macOS)
import AppKit

/// Werkzeuge, die OSKAR sich selbst schreibt: Fehlt eine Fähigkeit, baut er ein kleines Programm (Swift oder Python), prüft es,
/// benutzt es und behält es für das nächste Mal. Behalten wird nur, was eine Fähigkeit ist und nicht ein einzelnes Ergebnis (`reusable`):
/// Inhalte kommen über input. Jedes Werkzeug merkt sich funktionierende Eingaben; eine neue Fassung muss sie weiterhin schaffen.
/// Normalerweise läuft es abgeschottet: kein Netz, keine anderen Programme, Schreiben nur in den eigenen Ausgabeordner – bestehende Dateien
/// kann es nicht verändern, deshalb ohne Rückfrage. Braucht es mehr (`full_access`), sieht der Nutzer den Code und gibt jeden Lauf frei.
@MainActor
enum OwnTools {
    struct Entry: Codable { var name: String; var about: String; var language: String; var full: Bool; var code: String
        /// Eingaben, mit denen es schon funktioniert hat. Die erste bestimmt die Felder in der Übersicht. Fehlt bei älteren Werkzeugen.
        var examples: [JSON]? = nil
    }
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

    static let description = "Baut dir selbst ein neues Werkzeug, wenn dir eine Fähigkeit fehlt, und behält es dauerhaft. Bevor du sagst „das kann ich nicht“: Lässt es sich auf einem Mac programmieren, dann bau es hiermit "
        + "(Bilder bearbeiten und Collagen, Ton analysieren und schneiden, Takt erkennen, PDFs umbauen, Daten auswerten, Formate umwandeln, rechnen, erzeugen …). "
        + "Bau eine Fähigkeit, nicht ein Ergebnis: Der Code enthält das Können, input den Inhalt. Also „3D-Modell“ mit Formen, Farben und Rundung als Feldern statt „Stern3D“; „Audio-Mix“ mit einer Liste von Abschnitten statt zwei fester Lieder; Listen statt genau zwei Dateien. "
        + "Alles, was beim nächsten ähnlichen Wunsch anders sein könnte (Dateien, Texte, Farben, Maße, Zeiten, Anzahl, Stil), ist ein Feld mit sinnvollem Standardwert. Nicht übertreiben: eine Fähigkeit pro Werkzeug, keine Funktionen auf Vorrat. "
        + "Erst schauen, was schon gebaut ist: Passt eins, nimm run. Fehlt ihm nur etwas, hol den Code mit read, erweitere ihn und ruf make mit demselben name auf – alte Felder behalten ihre Bedeutung, OSKAR prüft das mit früheren Eingaben. "
        + "make prüft den Code, führt ihn mit input aus (immer mitgeben) und speichert ihn; run benutzt ein vorhandenes. Bei einem neuen Werkzeug gehört variant dazu: Eingaben für einen deutlich anderen Wunsch derselben Art (Haus statt Stern); OSKAR probiert beides aus. "
        + "Nur für etwas wirklich Einmaliges, das niemand noch einmal in anderer Form will: once true, dann wird es ausgeführt und nicht aufgehoben. "
        + "language swift (Standard: alle Apple-Frameworks wie AVFoundation, CoreImage, AppKit, PDFKit, Vision, Accelerate) oder python (nur Standardbibliothek, kein pip). "
        + "Ablauf im Programm: Eingaben als JSON aus der Umgebungsvariable OSKAR_INPUT lesen; Ergebnisdateien mit einfachem Dateinamen ins aktuelle Verzeichnis schreiben – OSKAR legt sie danach in den Zielordner; "
        + "Ergebnis mit print ausgeben; bei Fehlern klare Meldung und exit(1). Kein Fenster, keine Rückfragen. Swift ist ein Skript auf oberster Ebene, await geht dort. "
        + "Du siehst das Ergebnis nicht, also rechne sorgfältig: Bei Collagen und Layouts alle Bilder vollständig und unverzerrt zeigen (einpassen statt beschneiden), Abstände und Drehung einrechnen, nichts überlappen oder aus der Fläche ragen lassen; "
        + "Fotos mit CGImageSourceCreateThumbnailAtIndex und kCGImageSourceCreateThumbnailWithTransform laden, damit sie richtig herum stehen; in hoher Auflösung ausgeben. "
        + "Dateipfade gehören in input, nie in den Code; der Name fürs Ergebnis heißt dort immer out. about beschreibt die Fähigkeit allgemein und alle Felder. Fotos aus der Mediathek vorher mit photos export holen. "
        + "Es läuft abgeschottet: lesen ja, Internet und bestehende Dateien ändern nein. Nur wenn die Aufgabe das wirklich braucht, full_access true – dann bestätigt der Nutzer. "
        + "Kommt ein Fehler, verbessere den Code und ruf make mit demselben name noch einmal auf."

    static var folder: URL {
        #if DEBUG
        if let t = FilesSelfTest.folder { return t.appendingPathComponent("Werkzeuge") }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OSKAR/Werkzeuge")
    }

    static var all: [Entry] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) } }
    }
    /// Geht bei jeder Anfrage ans Modell mit und ändert sich deshalb nur, wenn sich ein Werkzeug ändert.
    static var catalog: String {
        // Wenige Werkzeuge ausführlich, viele knapp: Die Übersicht bleibt insgesamt etwa gleich lang
        let list = all, room = min(1100, max(160, 7000 / max(1, list.count)))
        return list.map { e in
            let fields = e.examples?.first.flatMap { if case .object(let o) = $0 { return o.keys.sorted().joined(separator: ", ") }; return nil } ?? ""
            return "\(e.name) – \(e.about.prefix(room))" + (fields.isEmpty ? "" : " [input: \(fields)]")
        }.joined(separator: "\n")
    }

    private static func key(_ s: String) -> String { String(VideoEffect.key(s).prefix(60)) }
    private static func find(_ name: String) -> Entry? { let k = key(name); return k.isEmpty ? nil : all.first { key($0.name) == k } }

    // MARK: Ablauf

    static func run(_ input: JSON) async throws -> String {
        let name = (input["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = input["timeout"]?.double
        switch input["action"]?.string ?? (input["code"] == nil ? "run" : "make") {
        case "list": return catalog.isEmpty ? "Noch keine eigenen Werkzeuge." : catalog
        case "read":
            guard let e = find(name) else { throw missing(name) }
            return "\(e.about)\n\(e.language)\(e.full ? ", voller Zugriff" : "")\(e.examples?.first.map { "\nFunktionierende Eingabe: " + $0.prettyString.prefix(1500) } ?? "")\n\n\(e.code)"
        case "delete":
            guard find(name) != nil else { throw missing(name) }
            try FileManager.default.removeItem(at: folder.appendingPathComponent(key(name) + ".json"))
            return "Werkzeug „\(name)“ gelöscht."
        case "make":
            let e = try entry(input)
            drafts[key(name)] = e
            let given = input["input"].flatMap { $0 == .null ? nil : $0 }, once = input["once"]?.bool == true, old = find(name)
            if once {
                let bench = try await prepare(e)
                defer { bench.clear() }
                let done = try deliver(try await launch(bench, e, resolved(given ?? [:]), timeout), e, input)
                drafts[key(name)] = nil
                return done + "\nEinmalig ausgeführt, nicht gespeichert."
            }
            guard let given else { throw Problem("input fehlt: Gib die Eingaben für diesen Lauf mit. Der Code ist gemerkt – ruf make mit name und input noch einmal auf, ohne code.") }
            if let why = reusable(e, given) { throw Problem(why + retry) }
            if old == nil, let near = similar(e), input["separate"]?.bool != true || doubted.insert(key(name) + "/" + key(near.name)).inserted {
                doubted.insert(key(name) + "/" + key(near.name))
                throw Problem("Es gibt schon „\(near.name)“ – \(near.about.prefix(200))\nKann es das schon, nimm run. Sonst bau daraus EIN Werkzeug für beides: erweitere den Code unten, sodass alte Eingaben weiter gelten, und ruf make mit name „\(near.name)“ auf. "
                    + "Ein anderer Gegenstand oder Inhalt ist keine andere Fähigkeit (Haus und Stern sind beides 3D-Modelle). Nur wenn die Technik eine ganz andere ist: make mit name „\(name)“, input, variant und separate true, ohne code (ist gemerkt).\n\n\(near.code.prefix(16_000))")
            }
            // Ein neues Werkzeug beweist an einem zweiten, deutlich anderen Wunsch, dass es eine Fähigkeit ist
            let variant = old == nil ? try proof(e, given, input["variant"]) : Optional<JSON>.none
            let bench = try await prepare(e)
            defer { bench.clear() }
            try await stillWorks(bench, e, old)
            let values = resolved(given), run = try await launch(bench, e, values, timeout)
            var other: (JSON, Double)?
            if let variant, !e.full {
                let x = resolved(variant)
                do { other = (x, try await launch(bench, e, x, timeout).seconds) } catch {
                    throw Problem("Der Wunsch klappt, aber nicht die variant – das Werkzeug ist noch zu speziell:\n\(variant.prettyString.prefix(600))\n\(error.localizedDescription)")
                }
            }
            let result = try deliver(run, e, input)
            // Erst behalten, wenn es läuft – ein kaputtes Werkzeug soll ein funktionierendes nicht ersetzen
            var saved = e
            saved.examples = remembered(old?.examples ?? [], values, run.seconds)
            // Die Variante zählt auch bei gleichen Feldern: Sie ist der zweite Maßstab für spätere Fassungen
            if let (x, seconds) = other, seconds < 60, saved.examples?.contains(x) == false { saved.examples?.append(x) }
            try save(saved)
            drafts[key(name)] = nil
            return "Werkzeug „\(name)“ \(old == nil ? "gebaut und dauerhaft gespeichert" : "erweitert, frühere Eingaben funktionieren weiter").\n" + result
        default:
            guard var e = find(name) else { throw missing(name) }
            let bench = try await prepare(e)
            defer { bench.clear() }
            let values = resolved(input["input"] ?? [:]), run = try await launch(bench, e, values, timeout)
            let result = try deliver(run, e, input)
            let known = e.examples ?? [], more = remembered(known, values, run.seconds)
            if more != known { e.examples = more; try? save(e) }
            return result
        }
    }

    // MARK: Nachhaltigkeit

    /// Zuletzt geschickter Code je Name: Scheitert nur die Eingabe oder die Einordnung, muss das Modell nicht alles noch einmal schreiben.
    private static var drafts: [String: Entry] = [:]
    private static let retry = " Ist es wirklich einmalig, ruf make mit name, input und once true auf, ohne code (ist gemerkt)."

    /// Worauf schon einmal hingewiesen wurde – beim zweiten Mal gilt die Entscheidung des Modells.
    private static var doubted: Set<String> = []

    private static func proof(_ e: Entry, _ given: JSON, _ variant: JSON?) throws -> JSON {
        let ask = "Gib in variant vollständige Eingaben für einen deutlich anderen Wunsch derselben Art mit (beim 3D-Modell etwa ein Haus statt eines Sterns, beim Diagramm andere Daten und Beschriftung). OSKAR probiert beides aus. Kann der Code das noch nicht, mach ihn allgemeiner: Inhalt als Liste oder Beschreibung in input statt fester Form im Code, und einen Namen für die Fähigkeit. "
        guard let variant, case .object(let v) = variant, !v.isEmpty else { throw Problem("variant fehlt. " + ask + "Den Code nur mitschicken, wenn er sich ändert." + retry) }
        func content(_ j: JSON) -> [String] {
            switch j {
            case .object(let o): return o.filter { !resultName($0.key) }.sorted { $0.key < $1.key }.flatMap { [$0.key] + content($0.value) }
            case .array(let a): return ["#\(a.count)"] + a.flatMap(content)
            case .string(let s): return [s]
            default: return []
            }
        }
        // Gleiche Felder und Texte, nur andere Zahlen: dann ist es eher derselbe Gegenstand in anderer Größe
        if content(variant) == content(given), doubted.insert(key(e.name) + "/zahlen").inserted {
            throw Problem("variant unterscheidet sich nur in Zahlen, das ist derselbe Inhalt in anderer Größe. " + ask + "Ist es wirklich ein reines Zahlenwerkzeug (z. B. ein Rechner), ruf make ohne code noch einmal genauso auf.")
        }
        if let why = reusable(e, variant) { throw Problem("variant: " + why) }
        return variant
    }

    private static func entry(_ input: JSON) throws -> Entry {
        let name = (input["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), draft = drafts[key(name)]
        let code = input["code"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? draft?.code ?? ""
        if code.isEmpty, let known = find(name) { throw Problem("„\(known.name)“ ist schon gebaut: benutz es mit run und input. make ist nur zum Erweitern da und braucht den vollständigen neuen Code (alter mit read).") }
        guard !key(name).isEmpty, !code.isEmpty else { throw Problem("name und code gehören dazu. Der Code muss vollständig dabei sein.") }
        guard code.utf8.count <= 60_000 else { throw Problem("Der Code ist zu lang (höchstens 60.000 Zeichen).") }
        let language = (input["language"]?.string ?? draft?.language ?? "swift").lowercased()
        guard ["swift", "python"].contains(language) else { throw Problem("language ist swift oder python.") }
        return Entry(name: name, about: input["about"]?.string ?? draft?.about ?? name, language: language, full: input["full_access"]?.bool ?? draft?.full ?? false, code: code)
    }

    private static func save(_ e: Entry) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(e).write(to: folder.appendingPathComponent(key(e.name) + ".json"), options: .atomic)
    }

    /// Warum sich das Werkzeug nicht zum Aufheben eignet, oder nil. Gemessen am Code, denn bitten allein genügt nicht.
    static func reusable(_ e: Entry, _ input: JSON) -> String? {
        guard case .object(let fields) = input, !fields.isEmpty else {
            return "Das Werkzeug hat keine Eingaben und könnte immer nur dasselbe Ergebnis liefern. Mach aus dem Inhalt (Formen, Texte, Farben, Maße, Dateien …) Felder in input, mit Standardwerten."
        }
        let code = e.code.components(separatedBy: "\n").filter { l in let s = l.trimmingCharacters(in: .whitespaces); return !s.hasPrefix("//") && !s.hasPrefix("#") }.joined(separator: "\n")
        guard code.contains("OSKAR_INPUT") else { return "Der Code liest die Umgebungsvariable OSKAR_INPUT nicht, die Eingaben wären wirkungslos." }
        if let r = code.range(of: #"["'/](Users/|~/|(Downloads|Desktop|Documents|Pictures|Movies|Music)/)[^"'\n]*["']"#, options: .regularExpression) {
            return "Im Code steht ein fester Ort: \(code[r].prefix(120)). Dateien gehören in input."
        }
        let unused = fields.keys.filter { code.range(of: #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: $0) + #"(?![\p{L}\p{N}_])"#, options: .regularExpression) == nil }.sorted()
        guard unused.isEmpty else { return "Der Code benutzt diese Felder aus input nicht: \(unused.joined(separator: ", "))." }
        guard fields.contains(where: { !outputOnly($0.key, $0.value) }) else {
            return "Wählbar ist nur, wie die Ergebnisdatei heißt – der Inhalt steht fest im Code. Mach den Inhalt (Formen, Texte, Farben, Maße, Dateien …) zu Feldern in input, mit Standardwerten."
        }
        return nil
    }

    private static func resultName(_ field: String) -> Bool {
        let f = field.lowercased()
        return f.hasPrefix("out") || f.hasPrefix("ausgabe") || f.hasPrefix("ziel") || ["filename", "dateiname", "name", "format", "formate", "formats"].contains(f)
    }

    /// Feld, das nur das Ergebnis benennt: „out“, „name“ oder ein Dateiname, den es noch nicht gibt.
    private static func outputOnly(_ name: String, _ value: JSON) -> Bool {
        if resultName(name) { return true }
        guard let s = value.string, s.count < 200, !s.contains("\n") else { return false }
        return s.range(of: #"^[^/]+\.[A-Za-z0-9]{2,5}$"#, options: .regularExpression) != nil && !s.contains("://") && (try? MacFiles.existing(s)) == nil
    }

    /// Ein vorhandenes Werkzeug, das nach Name und Beschreibung dieselbe Fähigkeit meint.
    static func similar(_ e: Entry) -> Entry? {
        let filler: Set<String> = ["erzeugt", "erstellt", "macht", "eine", "einen", "einem", "einer", "eines", "oder", "und", "input", "datei", "dateien", "dateiname", "pfad", "pfade", "liste", "ausgabe", "optional", "standard",
                                   "werkzeug", "beliebige", "beliebigen", "mehrere", "exportiert", "schreibt", "speichert", "name", "felder", "keine", "nach", "sich", "wird", "werden", "aus", "als", "mit", "für", "den", "das", "die", "der", "des", "auf", "zum", "zur", "von", "ein"]
        func words(_ s: String) -> Set<String> {
            // Nur die Beschreibung, nicht die Felder dahinter
            let text = s.components(separatedBy: "Input:")[0].components(separatedBy: "input:")[0].lowercased()
            return Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { ($0.count > 3 || $0 == "3d" || $0 == "pdf") && !filler.contains($0) })
        }
        let mine = words(e.name + " " + e.about)
        return all.filter { key($0.name) != key(e.name) }.map { other -> (Entry, Double) in
            let theirs = words(other.name + " " + other.about)
            // Zusammensetzungen zählen mit: „3D-Modell“ und „Modells“
            let shared = mine.filter { a in theirs.contains { b in a == b || (min(a.count, b.count) >= 5 && (a.hasPrefix(b) || b.hasPrefix(a))) } }.count
            return (other, shared < 2 ? 0 : Double(shared) / Double(max(1, min(mine.count, theirs.count))))
        }.filter { $0.1 >= 0.3 }.max { $0.1 < $1.1 }?.0
    }

    /// Höchstens drei Eingaben mit verschiedenen Feldern. Langes bleibt draußen, sonst dauert jede Erweiterung ewig.
    private static func remembered(_ old: [JSON], _ new: JSON, _ seconds: Double) -> [JSON] {
        func shape(_ j: JSON) -> String {
            switch j {
            case .object(let o): return "{" + o.sorted { $0.key < $1.key }.map { $0.key + shape($0.value) }.joined(separator: ",") + "}"
            case .array(let a): return "[" + Set(a.map(shape)).sorted().joined(separator: ",") + "]"
            default: return ""
            }
        }
        guard case .object(let o) = new, !o.isEmpty, seconds < 60, ((try? new.data().count) ?? .max) < 8_000, old.count < 3, !old.contains(where: { shape($0) == shape(new) }) else { return old }
        return old + [new]
    }

    /// Die neue Fassung muss frühere Eingaben weiterhin schaffen und gleich viele Dateien derselben Art liefern wie die alte.
    private static func stillWorks(_ bench: Bench, _ e: Entry, _ old: Entry?) async throws {
        // Mit vollem Zugriff hätte ein Probelauf echte Folgen
        guard let old, !old.full, !e.full, let examples = old.examples, !examples.isEmpty else { return }
        let usable = examples.filter { !paths($0).contains { !FileManager.default.fileExists(atPath: $0) } }
        guard !usable.isEmpty else { return }
        ToolBox.progress?("Prüfe, ob „\(e.name)“ noch alles kann …")
        let before = try? await prepare(old)
        defer { before?.clear() }
        for x in usable {
            func kinds(_ r: Run) -> [String] { r.files.map { $0.pathExtension.lowercased() }.sorted() }
            // Schafft es auch die alte Fassung nicht (mehr), ist die Eingabe kein Maßstab
            guard let before, let was = try? await launch(before, old, x, 120) else { continue }
            let why: String
            do {
                let now = try await launch(bench, e, x, 120)
                if kinds(now) == kinds(was) { continue }
                why = "Es entstehen andere Dateien: bisher \(kinds(was).joined(separator: ", ")), jetzt \(kinds(now).joined(separator: ", "))."
            } catch { why = error.localizedDescription }
            throw Problem("Die neue Fassung kann etwas nicht mehr, das „\(old.name)“ bisher konnte; die alte bleibt gespeichert. Frühere Eingabe:\n\(x.prettyString.prefix(1200))\n\(why)\nBehalte die alten Felder und ihre Bedeutung und ergänze nur.")
        }
    }

    private static func paths(_ j: JSON) -> [String] {
        switch j {
        case .string(let s): return s.hasPrefix("/") && s.count < 1000 && !s.contains("\n") ? [s] : []
        case .array(let a): return a.flatMap(paths)
        case .object(let o): return o.values.flatMap(paths)
        default: return []
        }
    }

    private static func missing(_ name: String) -> Problem {
        Problem("Ein eigenes Werkzeug „\(name)“ gibt es noch nicht. Bau es mit make (name, about, code, input)." + (catalog.isEmpty ? "" : " Vorhanden:\n\(catalog)"))
    }

    /// Ausführen, das mehr darf als lesen und Neues anlegen, gibt der Nutzer jedes Mal frei.
    /// Gespeichertes Werkzeug, das dieser Aufruf nur startet – nil, wenn er Code mitbringt oder ändert.
    static func savedForRun(_ input: JSON) -> (name: String, code: String)? {
        guard input["code"] == nil, (input["action"]?.string ?? "run") == "run", let e = find(input["name"]?.string ?? ""), e.full else { return nil }
        return (e.name, e.language + "\n" + e.code)
    }

    static func question(_ input: JSON) -> String? {
        let action = input["action"]?.string ?? (input["code"] == nil ? "run" : "make")
        let name = input["name"]?.string ?? "", e: Entry
        switch action {
        case "make":
            // Auch gemerkter Code zählt. Ohne input läuft nichts, außer bei once
            guard let draft = try? entry(input), draft.full, input["once"]?.bool == true || (input["input"] ?? .null) != .null else { return nil }
            e = draft
        case "list", "read", "delete": return nil
        default: guard let saved = find(name), saved.full else { return nil }; e = saved
        }
        let args = input["input"].map { $0.prettyString } ?? ""
        return "Selbst gebautes Werkzeug „\(e.name)“ mit vollem Zugriff ausführen (\(e.about)).\nEingaben: \(args.prefix(300))\n\n\(e.code)"
    }

    /// Übersetztes Werkzeug in seinem eigenen Ordner; jeder Lauf bekommt darin einen frischen Ausgabeordner.
    private struct Bench { let base: URL, source: URL, profile: URL, binary: URL, env: [String: String]
        func clear() { try? FileManager.default.removeItem(at: base) }
    }
    private struct Run { let text: String, problem: String, files: [URL], seconds: Double }

    private static func command(_ bench: Bench, _ command: [String], boxed: Bool, in folder: URL, env: [String: String], _ limit: Double) async throws -> Subprocess.Result {
        let boxing = ["-D", "WORK=\(bench.base.path)", "-D", "TEMP=\(realPath(FileManager.default.temporaryDirectory.path))", "-D", "HOME=\(realPath(NSHomeDirectory()))", "-f", bench.profile.path]
        return boxed ? try await Subprocess.run("/usr/bin/sandbox-exec", boxing + command, folder: folder, environment: env, timeout: limit)
            : try await Subprocess.run(command[0], Array(command.dropFirst()), folder: folder, environment: env, timeout: limit)
    }

    private static func prepare(_ e: Entry) async throws -> Bench {
        let fm = FileManager.default
        // Echter Pfad: Die Abschottung kennt keine Verknüpfungen (/var → /private/var)
        let base = URL(fileURLWithPath: realPath(fm.temporaryDirectory.path), isDirectory: true).appendingPathComponent("oskar-werkzeug-\(UUID().uuidString)")
        let tmp = base.appendingPathComponent("tmp")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var ready = false
        defer { if !ready { try? fm.removeItem(at: base) } }
        let source = base.appendingPathComponent(e.language == "python" ? "tool.py" : "main.swift"), profile = base.appendingPathComponent("regeln.sb"), binary = base.appendingPathComponent("tool")
        try e.code.write(to: source, atomically: true, encoding: .utf8)
        try rules.write(to: profile, atomically: true, encoding: .utf8)

        // Keine Umgebungsvariablen von OSKAR weitergeben – dort könnten Schlüssel stehen
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": tmp.path + "/", "LANG": "de_DE.UTF-8", "PYTHONDONTWRITEBYTECODE": "1", "PYTHONIOENCODING": "utf-8"]
        if let d = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] { env["DEVELOPER_DIR"] = d }
        let bench = Bench(base: base, source: source, profile: profile, binary: binary, env: env)
        ToolBox.progress?("Baue mir ein Werkzeug …")
        guard fm.fileExists(atPath: "/Applications/Xcode.app") || fm.fileExists(atPath: "/Library/Developer/CommandLineTools") else {
            throw Problem("Dafür fehlen Apples Entwicklerwerkzeuge auf diesem Mac. Der Nutzer kann sie im Terminal mit „xcode-select --install“ laden.")
        }
        let check = e.language == "python"
            ? try await command(bench, ["/usr/bin/python3", "-c", "import sys; compile(open(sys.argv[1],encoding='utf-8').read(),'tool.py','exec')", source.path], boxed: true, in: base, env: env, 60)
            : try await command(bench, ["/usr/bin/swiftc", "-O", "-swift-version", "5", "-disable-sandbox", "-suppress-warnings", "-module-cache-path", tmp.appendingPathComponent("module").path, "-o", binary.path, source.path], boxed: true, in: base, env: env, 240)
        guard check.status == 0 else {
            drafts[key(e.name)] = nil // sonst probiert das Modell denselben Code noch einmal
            throw Problem("Der Code lässt sich nicht übersetzen. Verbessere ihn und schick ihn vollständig in code mit:\n" + String((check.err + check.out).replacingOccurrences(of: base.path + "/", with: "").prefix(2500)))
        }
        ready = true
        return bench
    }

    private static func launch(_ bench: Bench, _ e: Entry, _ input: JSON, _ timeout: Double?) async throws -> Run {
        let fm = FileManager.default, out = bench.base.appendingPathComponent("out-\(UUID().uuidString.prefix(8))"), begun = Date()
        try fm.createDirectory(at: out, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var env = bench.env
        env["OSKAR_INPUT"] = String(decoding: try input.data(), as: UTF8.self)
        ToolBox.progress?("„\(e.name)“ arbeitet …")
        let limit = min(max(timeout ?? 180, 5), 1800)
        let r = try await command(bench, e.language == "python" ? ["/usr/bin/python3", bench.source.path] : [bench.binary.path], boxed: !e.full, in: out, env: env, limit)
        let text = MacShell.clip(r.out), problem = MacShell.clip(r.err.split(separator: "\n").filter { !$0.contains("NetworkStorageDB") && !$0.contains("Cache.db") }.joined(separator: "\n"))
        guard !r.timedOut else { throw Problem("Nach \(Int(limit)) s abgebrochen. Endlosschleife? Sonst timeout erhöhen (höchstens 1800).\n\(text)") }
        guard r.status == 0 else {
            throw Problem("Das Werkzeug brach ab (Exit \(r.status)). Lag es an der Eingabe, ruf es mit richtiger Eingabe noch einmal auf; sonst verbessere den Code und ruf make erneut auf:\n\(problem)\n\(text)"
                + ((problem + text).contains("not permitted") ? "\nEs läuft abgeschottet: Ergebnisse nur ins aktuelle Verzeichnis schreiben, kein Internet." : ""))
        }

        let files = try fm.contentsOfDirectory(at: out, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)
            .filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }.sorted { $0.path < $1.path }
        return Run(text: text, problem: problem, files: files, seconds: -begun.timeIntervalSinceNow)
    }

    /// Ergebnisse in den Zielordner legen und dem Modell berichten.
    private static func deliver(_ run: Run, _ e: Entry, _ input: JSON) throws -> String {
        let fm = FileManager.default, files = run.files, text = run.text, problem = run.problem, wish = input["folder"]?.string, open = input["open"]?.bool != false
        var made: [URL] = []
        if !files.isEmpty {
            #if DEBUG
            let target = try FilesSelfTest.folder ?? MacFiles.target(wish, standard: "downloads")
            #else
            let target = try MacFiles.target(wish, standard: "downloads")
            #endif
            for f in files.prefix(500) {
                let to = try MacFiles.free(f.lastPathComponent, in: target)
                try fm.moveItem(at: f, to: to); made.append(to)
            }
        }
        // Nur Dokumente öffnen, nie etwas Ausführbares
        let harmless: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "tiff", "pdf", "mp4", "mov", "m4a", "mp3", "wav", "aiff", "txt", "csv", "md", "rtf"]
        var opened = false
        if open, made.count == 1, harmless.contains(made[0].pathExtension.lowercased()), mayOpen { NSWorkspace.shared.open(made[0]); opened = true }
        return [text.isEmpty ? "Gelaufen, ohne Textausgabe." : text,
                made.isEmpty ? "" : "Erstellt: " + made.prefix(30).map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: ", ") + (opened ? " (für den Nutzer geöffnet)" : "") + ". Liegt wirklich dort: nicht suchen, kopieren oder nachprüfen, sag dem Nutzer kurz, was es ist und wo.",
                problem.isEmpty ? "" : "Meldungen: " + String(problem.prefix(800))].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    #if DEBUG
    private static var mayOpen: Bool { FilesSelfTest.folder == nil }
    #else
    private static let mayOpen = true
    #endif

    private static func realPath(_ p: String) -> String {
        guard let c = realpath(p, nil) else { return p }
        defer { free(c) }
        return String(cString: c)
    }

    /// „downloads/lied.mp3“ in den Eingaben wird zum vollständigen Pfad.
    private static func resolved(_ j: JSON) -> JSON {
        switch j {
        case .string(let s):
            guard s.count < 400, s.contains("/") || s.contains("."), !s.contains("://"), !s.contains("\n"), let url = try? MacFiles.existing(s) else { return j }
            return .string(url.path)
        case .array(let a): return .array(a.map(resolved))
        case .object(let o):
            // Der Name fürs Ergebnis bleibt ein Name, auch wenn es vom letzten Mal schon eine Datei gibt, die so heißt
            return .object(Dictionary(uniqueKeysWithValues: o.map { k, v in (k, resultName(k) && v.string?.contains("/") == false ? v : resolved(v)) }))
        default: return j
        }
    }

    /// Spätere Regeln gelten vor früheren.
    private static let rules = """
    (version 1)
    (allow default)
    (deny network*)
    (deny file-write*)
    (allow file-write* (subpath (param "WORK")) (subpath (string-append (param "TEMP") "/TemporaryItems")) (regex (string-append "^" (regex-quote (param "TEMP")) "/NSIRD_")) (literal "/dev/null") (literal "/dev/stdout") (literal "/dev/stderr") (literal "/dev/dtracehelper") (literal "/dev/tty"))
    (deny file-read-data (subpath (string-append (param "HOME") "/Library")) (regex (string-append "^" (regex-quote (param "HOME")) "/\\\\.")) (regex #"/\\.(env|ssh|aws|gnupg|netrc)([./]|$)"))
    (allow file-read-data (subpath (string-append (param "HOME") "/Library/Mobile Documents/com~apple~CloudDocs")) (subpath (string-append (param "HOME") "/Library/Fonts")) (subpath (param "WORK")))
    (deny appleevent-send)
    (deny lsopen)
    (deny job-creation)
    (deny signal)
    (allow signal (target self) (target children))
    (deny device-microphone device-camera)
    (deny mach-lookup (global-name "com.apple.nsurlsessiond") (global-name "com.apple.pasteboard.1") (global-name "com.apple.tccd.system") (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.screencapture.interactive") (global-name "com.apple.replayd"))
    (deny process-exec (literal "/usr/bin/open") (literal "/usr/bin/osascript") (literal "/bin/launchctl") (literal "/usr/bin/security") (literal "/usr/bin/shortcuts") (literal "/usr/sbin/screencapture") (literal "/usr/bin/at") (literal "/usr/bin/crontab"))
    """
}
#endif
