import CryptoKit
import Foundation

/// „Immer erlauben“: Befehle, die ohne Rückfrage laufen dürfen. Regeln entstehen nur durch einen Klick in der Rückfrage oder
/// in den Einstellungen – nie durch das Modell oder per Stimme. Im Zweifel passt eine Regel nicht, dann wird wie immer gefragt.
/// Nachrichten, Anrufe, Zahlungen, Zugangsdaten und Klicks lassen sich nicht dauerhaft freigeben.
@MainActor
enum AllowRules {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        /// Terminal-Befehl: genau dieser, oder mit „ *“ am Ende alle, die so anfangen
        case shell
        /// Genau dieses AppleScript
        case script
        /// Alle AppleScripts, die nur diese App ansprechen
        case app
        case shortcut
        /// Selbst gebautes Werkzeug in genau dieser Fassung
        case tool

        var id: String { rawValue }
        var label: String {
            switch self {
            case .shell: "Terminal-Befehl"
            case .script: "AppleScript"
            case .app: "AppleScripts für eine App"
            case .shortcut: "Kurzbefehl"
            case .tool: "Eigenes Werkzeug"
            }
        }
        /// Lässt sich in den Einstellungen von Hand eintragen und ändern.
        var editable: Bool { self != .script && self != .tool }
    }

    struct Rule: Codable, Identifiable, Equatable {
        var id = UUID()
        var kind: Kind
        var value: String
        /// shell: Ordner, für den genau dieser Befehl freigegeben wurde. tool: Prüfsumme des Codes.
        var extra = ""
        var created = Date()

        var wide: Bool { kind == .app || kind == .shell && value.hasSuffix(" *") }
        func same(as o: Rule) -> Bool { kind == o.kind && value == o.value && extra == o.extra }

        /// Text im Menü der Rückfrage – sagt, wie weit die Erlaubnis reicht.
        var offer: String {
            switch kind {
            case .shell: wide ? "Alle Befehle mit „\(value.dropLast(2))“" : "Genau diesen Befehl"
            case .script: "Genau dieses Skript"
            case .app: "Skripte für \(value) (Senden und Löschen fragt weiter)"
            case .shortcut: "Kurzbefehl „\(value)“, mit jeder Eingabe"
            case .tool: "Werkzeug „\(value)“, solange der Code gleich bleibt"
            }
        }
    }

    // MARK: Speicher

    nonisolated static let key = "allowRules"

    static var all: [Rule] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Rule].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func add(_ rule: Rule) {
        guard !all.contains(where: rule.same) else { return }
        all.append(rule)
        SpotifyService.log("Immer erlaubt: \(rule.kind.rawValue) „\(rule.value.prefix(120))“")
    }

    // MARK: Prüfen

    /// Regel, die diesen Aufruf ohne Rückfrage erlaubt, oder nil.
    static func match(_ name: String, _ input: JSON, in rules: [Rule]? = nil) -> Rule? {
        let exact = candidates(name, input)
        guard !exact.isEmpty else { return nil }
        return (rules ?? all).first { rule in
            if rule.kind == .shell, rule.wide { return name == "mac_shell" && wideShell(rule.value, covers: text(input, "command"), folder: text(input, "folder")) }
            return exact.contains { $0.kind == rule.kind && $0.extra == rule.extra
                && (rule.kind == .app || rule.kind == .shortcut ? $0.value.lowercased() == rule.value.lowercased() : $0.value == rule.value) }
        }
    }

    /// Was die Rückfrage anbieten kann – vom Engen zum Weiten. Leer = nur einzeln erlauben.
    static func candidates(_ name: String, _ input: JSON) -> [Rule] {
        // Platzhalter für Zugangsdaten nie dauerhaft
        guard !input.prettyString.contains("⟨geheim") else { return [] }
        switch name {
        case "mac_shell":
            let command = text(input, "command"), folder = text(input, "folder")
            guard !command.isEmpty, !sends(command) else { return [] }
            var out = [Rule(kind: .shell, value: command, extra: folder)]
            if let w = widePattern(for: command), wideShell(w, covers: command, folder: folder) { out.append(Rule(kind: .shell, value: w)) }
            // Endet der Befehl selbst auf „ *“, sähe die genaue Regel wie eine weite aus
            return out.filter { !$0.wide || $0.extra.isEmpty && $0.value != command }
        case "mac_applescript":
            let script = text(input, "script")
            guard !script.isEmpty, !sends(code(script)?.code ?? script) else { return [] }
            var out = [Rule(kind: .script, value: script)]
            if let app = onlyApp(script) { out.append(Rule(kind: .app, value: app)) }
            return out
        case "run_shortcut":
            let n = text(input, "name")
            return n.isEmpty || input["action"]?.string == "list" ? [] : [Rule(kind: .shortcut, value: n)]
        #if os(macOS)
        case "own_tool":
            guard let t = OwnTools.savedForRun(input) else { return [] }
            return [Rule(kind: .tool, value: t.name, extra: fingerprint(t.code))]
        #endif
        default: return []
        }
    }

    private static func text(_ input: JSON, _ key: String) -> String {
        (input[key]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fingerprint(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Verschickt etwas in deinem Namen – das fragt immer.
    private static func sends(_ s: String) -> Bool { has(s, #"\bsend\b|\bsendmail\b|\bredirect\b"#) }
    private static func has(_ s: String, _ pattern: String) -> Bool { s.range(of: "(?i)" + pattern, options: .regularExpression) != nil }

    // MARK: Terminal

    /// Programme, die beliebigen Code starten, löschen, Rechte ändern oder ins Netz schreiben können: nur als genauer Befehl.
    private static let neverWide: Set<String> = [
        "sudo", "su", "doas", "sh", "bash", "zsh", "fish", "dash", "csh", "tcsh", "ksh", "perl", "ruby", "node", "deno", "bun", "php", "lua", "tclsh", "osascript",
        "env", "xargs", "find", "eval", "exec", "source", ".", "command", "builtin", "noglob", "nohup", "time", "nice", "caffeinate", "parallel", "watch", "expect", "script", "screen", "tmux",
        "rm", "rmdir", "unlink", "srm", "dd", "diskutil", "hdiutil", "defaults", "plutil", "plistbuddy", "launchctl", "security", "tccutil", "csrutil", "spctl", "codesign",
        "networksetup", "scutil", "systemsetup", "dscl", "ssh", "scp", "sftp", "rsync", "curl", "wget", "nc", "telnet", "ftp", "tar", "awk", "gawk", "sed", "gsed", "tee", "ln", "install",
        "make", "npx", "pipx", "uvx", "swift", "swiftc", "clang", "gcc", "chmod", "chown", "chflags", "chgrp", "xattr", "kill", "killall", "pkill", "crontab", "at", "batch",
        "mail", "mailx", "shortcuts", "automator", "open", "vim", "vi", "ed", "ex", "emacs", "nano", "less", "more", "man", "alias", "function", "trap", "set", "export", "cd",
    ]
    /// Hier sagt erst das zweite Wort, was passiert.
    private static let needsVerb: Set<String> = ["git", "npm", "yarn", "pnpm", "brew", "gh", "docker", "pip", "pip3", "uv", "cargo", "go", "gem", "xcrun", "xcodebuild", "kubectl", "aws", "gcloud", "az", "tmutil"]
    private static let riskyVerbs: Set<String> = ["config", "bisect", "submodule", "filter-branch", "rebase", "clean", "exec", "run", "x", "dlx", "extension", "alias", "auth", "api", "delete", "rm"]

    /// „git commit -m x“ → „git commit *“; nil, wenn sich das nicht breit erlauben lässt.
    static func widePattern(for command: String) -> String? {
        let w = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let program = w.first else { return nil }
        let base = needsVerb.contains(program.lowercased()) ? w.prefix(2).joined(separator: " ") : program
        let pattern = base + " *"
        return wideProblem(pattern) == nil ? pattern : nil
    }

    /// Warum eine weite Regel („… *“) nicht geht, oder nil.
    static func wideProblem(_ pattern: String) -> String? {
        let w = pattern.dropLast(2).split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = w.first else { return "Vor dem Sternchen muss ein Befehl stehen." }
        guard w.allSatisfy({ has($0, #"^[\p{L}\p{N}_./:@%+,~-]+$"#) }) else { return "Vor dem Sternchen sind nur einfache Wörter möglich." }
        let program = (first as NSString).lastPathComponent.lowercased()
        if neverWide.contains(program) || has(program, #"^(python|pypy)"#) || first.hasPrefix("-") {
            return "„\(program)“ kann zu viel, um es mit Sternchen zu erlauben. Trag den genauen Befehl ein."
        }
        if needsVerb.contains(program) {
            guard w.count > 1, !w[1].hasPrefix("-") else { return "Bei „\(program)“ gehört der Unterbefehl dazu, zum Beispiel „\(program) \(program == "git" ? "commit" : "install") *“." }
            if riskyVerbs.contains(w[1].lowercased()) { return "„\(program) \(w[1])“ kann zu viel, um es mit Sternchen zu erlauben. Trag den genauen Befehl ein." }
        }
        return nil
    }

    /// Passt der Befehl zur weiten Regel? Nur ein einzelner schlichter Befehl: keine Ketten, Umleitungen oder Variablen,
    /// keine versteckten Dateien, Systemordner oder Library – sonst ließe sich damit mehr anstellen als freigegeben.
    static func wideShell(_ pattern: String, covers command: String, folder: String) -> Bool {
        guard wideProblem(pattern) == nil, !sends(command) else { return false }
        let base = pattern.dropLast(2)
        guard command == base || command.hasPrefix(base + " ") else { return false }
        if has(command, #"[`$<>|;&\\\n\r(){}!#^]|--upload-pack|--receive-pack|--exec\b|ext::"#) { return false }
        // Platzhalter nur im letzten Teil eines Pfads („Bilder/*.jpg“), sonst träfe „~/L*/…“ doch die Library
        if has(command, #"[*?\[][^\s]*/"#) { return false }
        let paths = (command + " " + folder).replacingOccurrences(of: #"["']"#, with: "", options: .regularExpression)
        return !has(paths, #"(^|[\s/=:])\.[^\s/]|/?\blibrary\b|(^|[\s=:])/(etc|usr|bin|sbin|system|private|var|opt|dev|applications)\b|\.app\b"#)
    }

    // MARK: AppleScript

    /// Apps, über die ein Skript beliebige andere Programme steuern oder Code starten könnte.
    private static let neverApps = #"^(system events|terminal|iterm\d?|ghostty|warp|script editor|skripteditor|automator|shortcuts( events)?|kurzbefehle|system settings|system preferences|systemeinstellungen|keychain access|schlüsselbundverwaltung|passwords|passwörter|oskar)$"#
    /// Was trotz Freigabe der App weiter gefragt wird: löschen, Code starten, Tasten, Dateien schreiben, beenden.
    private static let neverInApp = #"\b(delete|remove|erase|empty|trash|eject|restart|sleep|quit|do shell script|do script|run|load|store|execute|javascript|keystroke|key code|click|perform|write|set eof|open|mount|replacing|use|rules?|shut down|log out|buy|purchase|clipboard)\b"#

    static func appProblem(_ app: String) -> String? {
        if app.isEmpty { return "Der Name der App fehlt." }
        return has(app, neverApps) ? "„\(app)“ kann andere Programme steuern und lässt sich nicht als Ganzes erlauben." : nil
    }

    /// Spricht das Skript ausschließlich eine App an und tut nichts aus `neverInApp`? Dann deren Name.
    static func onlyApp(_ script: String) -> String? {
        guard let (code, literals) = code(script), !sends(code), !has(code, neverInApp), !has(code, #"[|«»]"#) else { return nil }
        // Jedes „application“ muss direkt von seinem Namen in Anführungszeichen gefolgt sein (im Code steht dort ⟨n⟩)
        guard let re = try? NSRegularExpression(pattern: #"(?i)\b(?:application|app)\b(?:\s*⟨(\d+)⟩)?"#) else { return nil }
        let ns = code as NSString
        var apps: [String] = []
        for m in re.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            guard m.range(at: 1).location != NSNotFound, let i = Int(ns.substring(with: m.range(at: 1))) else { return nil }
            apps.append(literals[i])
        }
        guard let app = apps.first, apps.allSatisfy({ $0.lowercased() == app.lowercased() }), appProblem(app) == nil else { return nil }
        return app
    }

    /// Skript ohne Textinhalte und Kommentare: „ich sende dir …“ in einem Mailtext ist kein Befehl. Texte stehen als ⟨n⟩ darin.
    /// nil, wenn sich nicht sicher trennen lässt, was Code ist und was Text.
    static func code(_ script: String) -> (code: String, literals: [String])? {
        guard !script.contains("⟨") else { return nil }
        let c = Array(script.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var out = "", literals: [String] = [], i = 0
        while i < c.count {
            let two = i + 1 < c.count ? String(c[i...i + 1]) : ""
            if c[i] == "\"" {
                var s = ""
                i += 1
                while i < c.count, c[i] != "\"" {
                    if c[i] == "\\" { i += 1; guard i < c.count else { return nil } }
                    s.append(c[i]); i += 1
                }
                guard i < c.count else { return nil } // Anführungszeichen nicht geschlossen
                out += "⟨\(literals.count)⟩"
                literals.append(s); i += 1
            } else if two == "(*" {
                return nil
            } else if two == "--" || c[i] == "#" {
                while i < c.count, c[i] != "\n" {
                    if "\"¬|".contains(c[i]) { return nil }
                    i += 1
                }
            } else if c[i] == "¬" {
                // Zeile geht weiter: „do ¬ shell script“ als ein Befehl lesen
                i += 1
                while i < c.count, c[i].isWhitespace { i += 1 }
                if out.last != " " { out += " " }
            } else {
                // Mehrere Leerzeichen sind für AppleScript eins
                if c[i] != "\n", c[i].isWhitespace { if out.last != " " { out += " " } } else { out.append(c[i]) }
                i += 1
            }
        }
        return (out, literals)
    }

    // MARK: Von Hand eintragen

    /// Eingabe aus den Einstellungen prüfen. Fehler als Text für den Nutzer.
    static func checked(_ kind: Kind, _ value: String) -> (value: String, problem: String?) {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return (v, "Bitte etwas eintragen.") }
        switch kind {
        case .shell:
            if sends(v) { return (v, "Was etwas verschickt, fragt immer nach.") }
            if v.hasSuffix(" *") { return (v, wideProblem(v)) }
            return (v, nil)
        case .app: return (v, appProblem(v))
        default: return (v, nil)
        }
    }

    #if DEBUG
    /// „-oskarTestAllow YES“: nur Regeln prüfen, nichts ausführen und nichts speichern.
    static func selfTest() {
        func check(_ ok: Bool, _ what: String) { print("ALLOWTEST \(ok ? "ok  " : "FALSCH") | \(what)") }
        func sh(_ p: String, _ c: String, _ folder: String = "") -> Bool {
            match("mac_shell", ["command": .string(c), "folder": .string(folder)], in: [Rule(kind: .shell, value: p)]) != nil
        }
        func mail(_ s: String) -> Bool { match("mac_applescript", ["script": .string(s)], in: [Rule(kind: .app, value: "Mail")]) != nil }
        check(sh("mkdir *", "mkdir Neu"), "weite Regel passt")
        check(sh("mkdir *", "mkdir 'Neuer Ordner'"), "Anführungszeichen gehen")
        check(!sh("mkdir *", "mkdirx a"), "anderer Befehl nicht")
        check(sh("git commit *", "git commit -m 'Hallo'"), "git commit passt")
        check(!sh("git commit *", "git push"), "git push nicht")
        for c in ["mkdir a; rm -rf b", "mkdir a && rm b", "mkdir $(rm b)", "mkdir `rm b`", "mkdir a\nrm b", "mkdir a > ~/x", "mkdir a | sh", "mkdir a & rm b"] {
            check(!sh("mkdir *", c), "Kette fragt: \(c.replacingOccurrences(of: "\n", with: "⏎"))")
        }
        for c in ["cp a ~/.zshrc", "cp a \".\"zshrc", "cp a ~/Library/Preferences/x.plist", "cp a ~/L*/x", "cp a /etc/hosts", "cp a ../.ssh/config"] { check(!sh("cp *", c), "heikler Ort fragt: \(c)") }
        check(!sh("cp *", "cp a b.plist", "~/Library/Preferences"), "heikler Ordner fragt")
        check(sh("cp *", "cp Bilder/*.jpg Ziel"), "Sternchen am Pfadende geht")
        for p in ["rm *", "sudo *", "python3 *", "/bin/zsh *", "git *", "git config *", "A=1 *", " *"] { check(wideProblem(p) != nil, "nicht mit Sternchen: \(p)") }
        check(sh("rm alt.txt", "rm alt.txt") && !sh("rm alt.txt", "rm neu.txt"), "genauer Befehl nur genau so")
        check(!sh("rm alt.txt", "rm alt.txt", "~/Documents"), "genauer Befehl nur im selben Ordner")
        check(candidates("mac_shell", ["command": "rm *"]).isEmpty, "„rm *“ wird nicht zur weiten Regel")
        check(mail("tell application \"Mail\"\nset r to reply m with opening window\nset content of r to \"Ich send dir das, delete nichts\"\nsave r\nend tell"), "Mail-Entwurf passt")
        check(mail("tell application \"Mail\" -- Entwurf\nsave r\nend tell"), "Kommentar geht")
        for (s, what) in [("tell application \"Mail\" to send m", "senden"), ("tell application \"Mail\" to delete m", "löschen"),
                          ("tell application \"Mail\" to save r\ntell application \"Finder\" to make new folder", "zweite App"),
                          ("tell application \"Mail\"\ndo ¬\n shell script \"x\"\nend tell", "Shell über Zeilenumbruch"), ("tell application \"Mail\"\ndo  shell  script \"x\"\nend tell", "Shell mit Leerzeichen"),
                          ("tell application \"Mail\"\n-- \"\nsend m\n-- \"\nend tell", "in Kommentar versteckt"), ("tell application \"Mail\" to save r\ntell application x to save r", "App aus Variable"),
                          ("tell application \"Mail\" to save r\nrun script \"send m\"", "Skript im Skript"), ("tell application id \"com.apple.mail\" to save r", "App per Kennung"),
                          ("tell application \"Mail\" to «event emsgsend» m", "Rohbefehl"), ("save r", "ohne App")] { check(!mail(s), "Skript fragt: \(what)") }
        check(onlyApp("tell application \"System Events\" to get name") == nil && appProblem("Terminal") != nil, "System Events und Terminal nie ganz")
        check(candidates("mac_applescript", ["script": "tell application \"Mail\" to send m"]).isEmpty, "Senden lässt sich nicht dauerhaft erlauben")
        for t in ["send_message", "phone_call", "whatsapp_react", "mac_ui", "mac_click", "mac_type", "mac_key"] { check(candidates(t, ["text": "x", "name": "x"]).isEmpty, "nie dauerhaft: \(t)") }
        check(match("run_shortcut", ["name": "licht an"], in: [Rule(kind: .shortcut, value: "Licht an")]) != nil, "Kurzbefehl passt")
        check(match("run_shortcut", ["name": "Licht aus"], in: [Rule(kind: .shortcut, value: "Licht an")]) == nil, "anderer Kurzbefehl nicht")
        check(candidates("mac_shell", ["command": "echo ⟨geheim:1⟩ x"]).isEmpty, "Zugangsdaten nie")
        check(ActionPreview.make(question: "x", tool: "mac_shell", input: ["command": "mkdir a"]).always.count == 2, "Rückfrage bietet beides an")
        check(ActionPreview.make(question: "x", tool: "send_message", input: ["to": "A", "text": "x"]).always.isEmpty, "Nachricht bietet nichts an")
    }
    #endif
}
