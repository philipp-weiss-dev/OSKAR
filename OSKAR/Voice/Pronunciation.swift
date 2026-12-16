import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Macht Text sprechgerecht, bevor eine Stimme ihn vorliest: Daten, Uhrzeiten, Abkürzungen, Symbole und
/// Wörter mit eigener Aussprache (Namen, englische Begriffe). Gilt für Thorsten und die Apple-Stimmen.
/// Der angezeigte Text bleibt unverändert.
enum Pronunciation {

    // MARK: Wörterbuch

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var word: String
        var spoken: String
    }

    /// Eingebaute Aussprachen für Begriffe, die in OSKAR oft vorkommen. Der Nutzer kann sie überschreiben.
    static let builtIn: [String: String] = [
        "OSKAR": "Oskar", "Spotify": "Spottifei", "SafeWake": "Seif Weik", "Morning Briefing": "Morning Brifing",
        "Briefing": "Brifing", "iPhone": "Ei-Fohn", "iPad": "Ei-Päd", "iCloud": "Ei-Klaud", "Mac": "Mäck",
        "MacBook": "Mäckbuck", "Apple": "Äppel", "Apple Music": "Äppel Mjusik", "Claude": "Kload",
        "KI-Toolbox": "K I Tulbox", "Toolbox": "Tulbox", "KIT": "K I T", "WLAN": "W-Lan", "Wi-Fi": "Wai-Fai",
        "Bluetooth": "Blutuhs", "Playlist": "Pleilist", "Song": "Song", "Meeting": "Mieting", "Team": "Tiem",
        "Teams": "Tiems", "Call": "Kohl", "Update": "Apdeit", "Feedback": "Fiedbäck", "Workshop": "Wörkschopp",
        "Deadline": "Dedlein", "Homeoffice": "Hohm-Office", "Jazz": "Dschäss", "Queen": "Kwien",
        "The Beatles": "The Bietels", "Beatles": "Bietels", "YouTube": "Ju-Tjub", "WhatsApp": "Wotts-Äpp",
        "Google": "Guhgel", "Microsoft": "Maikrosoft", "Zoom": "Suhm", "E-Mail": "I-Mehl", "Email": "I-Mehl",
        "Weekend": "Wiekend", "Coach": "Kohtsch", "Fitness": "Fittness", "Workout": "Wörkaut",
        // Arbeit & Technik
        "Server": "Sörwer", "Release": "Rilies", "Releases": "Rilieses", "Browser": "Brauser", "Download": "Daunloud",
        "Downloads": "Daunlouds", "Upload": "Apploud", "Login": "Lockinn", "Logout": "Lockaut", "Account": "Äkaunt",
        "Password": "Passwörd", "Session": "Säschen", "Host": "Houst", "Hosts": "Housts", "Cloud": "Klaud",
        "Online": "Onnlein", "Offline": "Offlein", "Settings": "Settings", "Feature": "Fietscher", "Features": "Fietschers",
        "Bug": "Bagg", "Bugs": "Baggs", "Code": "Kohd", "Deploy": "Diploi", "Backend": "Bäckend", "Frontend": "Frontend",
        "Software": "Softwär", "Hardware": "Hardwär", "Computer": "Kompjuter", "Laptop": "Läpptopp", "Desktop": "Desktopp",
        "Display": "Displei", "Screen": "Skrien", "Screenshot": "Skrienschott", "Tool": "Tuhl", "Tools": "Tuhls",
        "Chat": "Tschätt", "Chats": "Tschätts", "Link": "Link", "Links": "Links", "Shortcut": "Schortkatt",
        "Shortcuts": "Schortkatts", "Ticket": "Tickett", "Support": "Sapport", "Newsletter": "Njusletter",
        "Inbox": "Innbocks", "Spam": "Spämm", "Startup": "Startapp", "Manager": "Mänätscher", "Business": "Bisness",
        "Office": "Offiss", "Workflow": "Wörkflou", "Dashboard": "Däschbord", "Invoice": "Invois", "InvoiceFlow": "Invois-Flou",
        "Flow": "Flou", "Termius": "Törmius", "OpenVPN": "Open V P N", "Connect": "Konnekt", "GitHub": "Gitt-Habb",
        "Slack": "Släck", "Notion": "Nohschen", "Outlook": "Autluck", "Chrome": "Krohm", "Firefox": "Feierfox",
        "Finder": "Fainder", "Xcode": "Ex-Kohd", "Safari": "Safari", "AirPods": "Ähr-Potts", "Smartphone": "Smartfohn",
        "Podcast": "Podkahst", "Streaming": "Strieming", "Stream": "Striem", "Timer": "Teimer", "Reminder": "Rimeinder",
        "Notes": "Nouts", "Shortlist": "Schortlist", "Online-Meeting": "Onnlein-Mieting", "Remote": "Rimout", "Call-in": "Kohl-in",
        // Alltag & Musik
        "Okay": "Okeh", "OK": "Okeh", "Sorry": "Sorri", "Happy": "Häppi", "Cool": "Kuhl", "Nice": "Neis", "Easy": "Iesi",
        "Lunch": "Lantsch", "Brunch": "Brantsch", "Dinner": "Dinner", "Coffee": "Koffi", "Running": "Ranning",
        "Jogging": "Dschogging", "Track": "Träck", "Tracks": "Träcks", "Shuffle": "Schaffel", "Skip": "Skipp",
        "Cover": "Kawer", "Remix": "Riemix", "Live": "Leif", "Charts": "Tschahrts", "Single": "Singel", "Artist": "Artist",
        "Feature-Track": "Fietscher-Träck", "Party": "Parti", "Event": "Iwent", "Events": "Iwents", "Weekend-Trip": "Wiekend-Trip",
        "Lifestyle": "Leifsteil", "Like": "Leik", "Likes": "Leiks", "Post": "Poust", "Story": "Stori", "Feed": "Fied",
    ]

    private static let key = "pronunciationEntries"

    static var entries: [Entry] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let e = try? JSONDecoder().decode([Entry].self, from: d) else { return [] }
            return e
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    // MARK: Aufbereiten

    /// `german`: Wörterbuch und deutsche Datumsform nur für deutsche Sätze – englische Texte liest die englische Stimme selbst.
    /// Lautschrift-Einträge („[ˈʃɪvoːn]“) werden für Thorsten in eine deutsch lesbare Schreibung umgesetzt.
    /// Persona-Namen als Wort sprechen: „J.A.R.V.I.S.“ und „JARVIS“ → „Jarvis“.
    static func personaNames(_ text: String) -> String {
        var t = text
        for p in Personas.custom {
            let letters = Array(p.name.filter(\.isLetter))
            guard letters.count >= 3 else { continue }
            let dotted = letters.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\.\s?"#) + #"\.?"#
            let caps = NSRegularExpression.escapedPattern(for: p.name.uppercased())
            for pat in [#"(?<![\p{L}\d])"# + dotted + #"(?![\p{L}\d])"#, #"(?<![\p{L}\d])"# + caps + #"(?![\p{L}\d])"#] {
                let opts: String.CompareOptions = pat.contains(#"\."#) ? [.regularExpression, .caseInsensitive] : .regularExpression
                t = t.replacingOccurrences(of: pat, with: p.spokenName, options: opts)
            }
        }
        return t
    }

    static func prepare(_ text: String, german: Bool = true) -> String {
        let text = personaNames(text)
        guard german else {
            return text.replacingOccurrences(of: #"[*_#`~|]"#, with: "", options: .regularExpression)
        }
        var t = text
        t = expandDates(t)
        t = applyRules(t)
        t = applyLexicon(t, ipa: { ipaToGerman($0) })
        t = spellAcronyms(t)
        t = fixHomographs(t)
        return t
    }

    // MARK: Abkürzungen, Zahlen, mehrdeutige Wörter

    /// Deutsche Buchstabennamen, so geschrieben, dass jede Stimme sie als Buchstaben liest.
    private static let letterNames: [Character: String] = [
        "A": "Ah", "B": "Beh", "C": "Zeh", "D": "Deh", "E": "Eh", "F": "Eff", "G": "Geh", "H": "Hah", "I": "Ih", "J": "Jott",
        "K": "Kah", "L": "Ell", "M": "Emm", "N": "Enn", "O": "Oh", "P": "Peh", "Q": "Kuh", "R": "Err", "S": "Ess", "T": "Teh",
        "U": "Uh", "V": "Fau", "W": "Weh", "X": "Ix", "Y": "Üpsilon", "Z": "Zett", "Ä": "Äh", "Ö": "Öh", "Ü": "Üh",
    ]
    /// Kürzel, die man als Wort spricht (NATO, nicht N-A-T-O).
    private static let acronymWords: Set<String> = [
        "NATO", "UNO", "UNESCO", "UNICEF", "NASA", "ESA", "DAX", "AIDS", "FIFA", "UEFA", "OPEC", "ASEAN", "PIN", "TÜV",
        "LAN", "GAU", "COVID", "DIN", "ISO", "RAM", "ROM", "CERN", "BAFÖG", "NEOS", "MINT", "ETF", "EFTA",
    ]
    /// Gemischte Kürzel, die buchstabiert werden.
    private static let mixedAcronyms: Set<String> = ["AfD", "GmbH", "KfW", "SpVgg", "BaWü", "WoW", "IoT", "PhD", "DiY"]

    static func spell(_ letters: String) -> String {
        letters.uppercased().compactMap { letterNames[$0] }.joined(separator: "-")
    }

    /// „EU“ → „Eh-Uh“, „G20“ → „Geh 20“, „LKWs“ → „Ell-Kah-Wehs“, „AfD“ → „Ah-Eff-Deh“; NATO & Co. bleiben Wörter,
    /// großgeschriebene deutsche Wörter („SEHR“) werden normal gelesen.
    static func spellAcronyms(_ s: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"(?<![\p{L}\d])([A-ZÄÖÜ][A-ZÄÖÜa-z]*?)(s?)(\d{0,4})(?![\p{L}\d])"#) else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let whole = ns.substring(with: m.range)
            let core = ns.substring(with: m.range(at: 1)), plural = ns.substring(with: m.range(at: 2)), digits = ns.substring(with: m.range(at: 3))
            var spoken: String?
            let allCaps = core.count >= 2 && core == core.uppercased() && core.count <= 6
            if mixedAcronyms.contains(core + plural) {
                spoken = spell(core + plural)
            } else if allCaps || (core.count == 1 && !digits.isEmpty) {
                if acronymWords.contains(core) || Personas.all.contains(where: { $0.name.uppercased() == core && !$0.isDefault }) {
                    spoken = core.prefix(1) + core.dropFirst().lowercased() + plural
                } else if core.count >= 4, isGermanWord(core.lowercased()) {
                    spoken = core.prefix(1) + core.dropFirst().lowercased() + plural
                } else {
                    spoken = spell(core) + plural
                }
                if !digits.isEmpty { spoken! += " " + digits }
            }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += spoken ?? whole
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    private static func isGermanWord(_ w: String) -> Bool {
        #if os(macOS)
        let checker = NSSpellChecker.shared
        guard let l = checker.availableLanguages.first(where: { $0 == "de" || $0.hasPrefix("de_") }) else { return false }
        return checker.checkSpelling(of: w, startingAt: 0, language: l, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        #elseif canImport(UIKit)
        guard let l = UITextChecker.availableLanguages.first(where: { $0.hasPrefix("de") }) else { return false }
        return UITextChecker().rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: (w as NSString).length),
                                                     startingAt: 0, wrap: false, language: l).location == NSNotFound
        #else
        return false
        #endif
    }

    /// Gleich geschriebene Wörter mit anderer Aussprache: „der Weg“ (lang) vs. „weg“ (kurz).
    static func fixHomographs(_ s: String) -> String {
        // Großes „Weg“ mitten im Satz ist das Nomen → langes e
        s.replacingOccurrences(of: #"(?<=[\p{Ll},;:] )Weg(s|es)?(?![\p{L}])"#, with: "Weeg$1", options: .regularExpression)
    }

    /// Zahlen als Wörter (für Stimmen, die Ziffern unsicher lesen): „20“ → „zwanzig“, „3,5“ → „drei Komma fünf“,
    /// „1.000“ → „tausend“, Jahre 1100–1999 als „neunzehnhundert…“.
    static func spellNumbers(_ s: String, language: String) -> String {
        let german = language.hasPrefix("de")
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: language.replacingOccurrences(of: "-", with: "_"))
        let sep = german ? "," : "."
        let group = german ? "." : ","
        let pattern = #"(?<![\p{L}\d])(\d{1,3}(?:\#(NSRegularExpression.escapedPattern(for: group))\d{3})+|\d+)(?:\#(NSRegularExpression.escapedPattern(for: sep))(\d+))?(?![\d])"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let intPart = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: group, with: "")
            guard let n = Int(intPart), n < 1_000_000_000 else { continue }
            var words: String
            if german, (1100...1999).contains(n), m.range(at: 2).location == NSNotFound, intPart.count == 4 {
                let hi = f.string(from: NSNumber(value: n / 100)) ?? "", lo = n % 100
                words = hi + "hundert" + (lo > 0 ? (f.string(from: NSNumber(value: lo)) ?? "") : "")
            } else {
                words = f.string(from: NSNumber(value: n)) ?? intPart
            }
            if m.range(at: 2).location != NSNotFound {
                let decimals = ns.substring(with: m.range(at: 2))
                words += (german ? " Komma " : " point ") + decimals.compactMap { Int(String($0)) }.map { f.string(from: NSNumber(value: $0)) ?? "" }.joined(separator: " ")
            }
            // NumberFormatter setzt weiche Trennstriche (U+00AD) – die würden manche Stimmen als Pause lesen
            words = words.replacingOccurrences(of: "\u{00AD}", with: "")
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + words
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Aufbereitung für die eigene (geklonte) Stimme: alle Regeln plus Zahlen als Wörter.
    static func forClone(_ text: String, language: String) -> String {
        let german = language.hasPrefix("de")
        return spellNumbers(prepare(text, german: german), language: language)
    }

    #if canImport(AVFoundation)
    /// Für Apple-Stimmen: Lautschrift-Einträge werden als echte IPA-Aussprache mitgegeben.
    static func prepareAttributed(_ text: String, german: Bool = true) -> NSAttributedString {
        guard german else { return NSAttributedString(string: prepare(text, german: false)) }
        var ipaParts: [(word: String, ipa: String)] = []
        var t = expandDates(text)
        t = applyRules(t)
        t = applyLexicon(t, ipa: { ipa in
            ipaParts.append((word: "x", ipa: ipa))
            return "\u{E000}\(ipaParts.count - 1)\u{E001}"
        })
        t = spellAcronyms(t)
        t = fixHomographs(t)
        let out = NSMutableAttributedString()
        var rest = Substring(t)
        while let open = rest.firstIndex(of: "\u{E000}"), let close = rest[open...].firstIndex(of: "\u{E001}"),
              let n = Int(rest[rest.index(after: open)..<close]), n < ipaParts.count {
            out.append(NSAttributedString(string: String(rest[..<open])))
            // Platzhalter-Text (ein Wort), dessen Aussprache die IPA-Angabe bestimmt
            out.append(NSAttributedString(string: "Wort", attributes: [
                NSAttributedString.Key(rawValue: AVSpeechSynthesisIPANotationAttribute): ipaParts[n].ipa]))
            rest = rest[rest.index(after: close)...]
        }
        out.append(NSAttributedString(string: String(rest)))
        return out
    }
    #endif

    /// Vorschau beim Anlegen eines Eintrags (noch nicht gespeichert).
    nonisolated(unsafe) static var preview: Entry?

    static func isIPA(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("[") && t.hasSuffix("]") && t.count > 2
    }

    /// Lautschrift (IPA) → deutsch lesbare Annäherung, z. B. [ˈʃɪvoːn] → „schiwohn“.
    static func ipaToGerman(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]/ "))
        let map: [(String, String)] = [
            ("ˈ", ""), ("ˌ", ""), ("‿", ""), (".", ""), ("̯", ""), ("̩", ""), ("z", "s"),
            ("ɑ̃", "ang"), ("ɔ̃", "ong"), ("ɛ̃", "äng"), ("œ̃", "öng"), ("̃", "n"),
            ("ts", "z"), ("tʃ", "tsch"), ("dʒ", "dsch"), ("pf", "pf"),
            ("aɪ", "ei"), ("aʊ", "au"), ("ɔʏ", "eu"), ("ɔɪ", "eu"), ("eɪ", "eh"), ("oʊ", "ou"), ("əʊ", "ou"),
            ("iː", "ie"), ("uː", "uh"), ("oː", "oh"), ("eː", "eh"), ("aː", "ah"), ("ɛː", "äh"), ("øː", "öh"), ("yː", "üh"),
            ("ɑː", "ah"), ("ɔː", "oh"), ("ɜː", "ör"), ("ɝ", "ör"),
            ("ʃ", "sch"), ("ʒ", "sch"), ("ç", "ch"), ("x", "ch"), ("χ", "ch"), ("ŋ", "ng"),
            ("θ", "s"), ("ð", "d"), ("ɹ", "r"), ("ʁ", "r"), ("ʀ", "r"), ("ɾ", "r"),
            ("æ", "ä"), ("ɛ", "ä"), ("ə", "e"), ("ɐ", "er"), ("ɪ", "i"), ("ʊ", "u"), ("ʏ", "ü"), ("œ", "ö"),
            ("ø", "ö"), ("y", "ü"), ("ɔ", "o"), ("ɒ", "o"), ("ʌ", "a"), ("ɑ", "a"), ("ɜ", "ö"),
            ("w", "u"), ("v", "w"), ("j", "j"), ("ɡ", "g"), ("ʔ", ""), ("ː", "h"),
        ]
        for (a, b) in map { t = t.replacingOccurrences(of: a, with: b) }
        // Stimmloses „s“ zwischen Vokalen als „ss“, damit eSpeak es nicht stimmhaft liest
        t = t.replacingOccurrences(of: #"(?<=[aeiouäöü])s(?=[aeiouäöü])"#, with: "ss", options: .regularExpression)
        return t
    }

    /// Eigene Einträge zuerst, längere Begriffe vor kürzeren (damit „Apple Music“ vor „Apple“ greift).
    /// `ipa` bestimmt, was für einen Lautschrift-Eintrag eingesetzt wird.
    private static func applyLexicon(_ s: String, ipa: (String) -> String) -> String {
        var map = builtIn
        for e in entries + [preview].compactMap({ $0 }) where !e.word.trimmingCharacters(in: .whitespaces).isEmpty {
            map[e.word.trimmingCharacters(in: .whitespaces)] = e.spoken
        }
        var t = s
        for (word, spoken) in map.sorted(by: { $0.key.count > $1.key.count }) where word != spoken {
            let esc = NSRegularExpression.escapedPattern(for: word)
            let pattern = "(?<![\\p{L}\\d])\(esc)(?![\\p{L}\\d])"
            guard t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            let replacement = isIPA(spoken) ? ipa(spoken.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))) : spoken
            // Groß-/Kleinschreibung egal, nur ganze Wörter
            t = t.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: replacement),
                                       options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    private static let rules: [(String, String)] = [
        // Uhrzeiten: „7:30“, „7.30 Uhr“, „07:00“
        (#"\b0?(\d{1,2})[:.]00\s*Uhr\b"#, "$1 Uhr"),
        (#"\b0?(\d{1,2}):00\b"#, "$1 Uhr"),
        (#"\b0?(\d{1,2})[:.]0?(\d{1,2})\s*Uhr\b"#, "$1 Uhr $2"),
        (#"\b0?(\d{1,2}):0?(\d{1,2})\b"#, "$1 Uhr $2"),
        (#"\b(\d{1,2})\s*[–-]\s*(\d{1,2})\s*Uhr\b"#, "$1 bis $2 Uhr"),
        // Einheiten und Symbole
        (#"\s*°\s*C\b"#, " Grad"),
        (#"\s*°"#, " Grad"),
        (#"(\d)\s*%"#, "$1 Prozent"),
        (#"(\d)\s*€"#, "$1 Euro"),
        (#"€\s*(\d)"#, "$1 Euro"),
        (#"(\d)\s*\$"#, "$1 Dollar"),
        (#"\bkm/h\b"#, "Kilometer pro Stunde"),
        (#"(\d)\s*km\b"#, "$1 Kilometer"),
        (#"(\d)\s*min\b\.?"#, "$1 Minuten"),
        (#"(\d)\s*Std\.?"#, "$1 Stunden"),
        (#"(\d)\s*kg\b"#, "$1 Kilo"),
        (#"(\d)\s*mm\b"#, "$1 Millimeter"),
        (#"\s&\s"#, " und "),
        (#"(\d)\s*[–-]\s*(\d)"#, "$1 bis $2"),
        (#"(\d)\s*\+\s*(\d)"#, "$1 plus $2"),
        // Abkürzungen
        (#"\bz\.\s?B\."#, "zum Beispiel"), (#"\bu\.\s?a\."#, "unter anderem"), (#"\bd\.\s?h\."#, "das heißt"),
        (#"\bca\."#, "circa"), (#"\bbzw\."#, "beziehungsweise"), (#"\busw\."#, "und so weiter"),
        (#"\bggf\."#, "gegebenenfalls"), (#"\bevtl\."#, "eventuell"), (#"\binkl\."#, "inklusive"),
        (#"\bNr\.\s?"#, "Nummer "), (#"\bDr\.\s?"#, "Doktor "), (#"\bProf\.\s?"#, "Professor "),
        (#"\bStr\.(?=\s|$)"#, "Straße"), (#"(?<=\p{L})str\.(?=\s|$)"#, "straße"), (#"\bSt\.\s(?=\p{Lu})"#, "Sankt "),
        (#"\bMo\.(?=\s|,)"#, "Montag"), (#"\bDi\.(?=\s|,)"#, "Dienstag"), (#"\bMi\.(?=\s|,)"#, "Mittwoch"),
        (#"\bDo\.(?=\s|,)"#, "Donnerstag"), (#"\bFr\.(?=\s|,)"#, "Freitag"), (#"\bSa\.(?=\s|,)"#, "Samstag"),
        (#"\bSo\.(?=\s|,)"#, "Sonntag"),
        // Links nur als Domain
        (#"https?://(?:www\.)?([^/\s]+)\S*"#, "$1"),
        // Formatierung, die man nicht hören soll
        (#"[–—]"#, ","),
        (#"[*_#`~|]"#, ""),
    ]

    private static func applyRules(_ s: String) -> String {
        var t = s
        for (p, r) in rules { t = t.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return t
    }

    // MARK: Datumsangaben

    private static let months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August",
                                 "September", "Oktober", "November", "Dezember"]
    private static let cardinals = ["", "ein", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn",
                                    "elf", "zwölf", "dreizehn", "vierzehn", "fünfzehn", "sechzehn", "siebzehn", "achtzehn",
                                    "neunzehn", "zwanzig"]

    /// 3 → „dritte“, 21 → „einundzwanzigste“ (Grundform ohne Endung „-n“).
    static func ordinal(_ n: Int) -> String {
        switch n {
        case 1: return "erste"
        case 3: return "dritte"
        case 7: return "siebte"
        case 8: return "achte"
        case 2...19: return cardinals[n] + "te"
        case 20: return "zwanzigste"
        case 30: return "dreißigste"
        case 21...29: return cardinals[n - 20] + "undzwanzigste"
        case 31: return "einunddreißigste"
        default: return "\(n)."
        }
    }

    /// „am 3.12.“ → „am dritten Dezember“, „03.12.2026“ → „dritte Dezember 2026“, „3. Dezember“ → „dritte Dezember“.
    private static func expandDates(_ s: String) -> String {
        var t = s
        let monthNames = months.joined(separator: "|")
        let patterns = [
            #"(?:\b((?i:am|vom|zum|bis zum|seit dem|ab dem|dem|den|ab))\s+)?\b(\d{1,2})\.(\d{1,2})\.(\d{4}|\d{2})?(?!\d)"#,
            #"(?:\b((?i:am|vom|zum|bis zum|seit dem|ab dem|dem|den|ab))\s+)?\b(\d{1,2})\.\s*(\#(monthNames))\b"#,
        ]
        for (i, p) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = t as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                func group(_ g: Int) -> String? {
                    let r = m.range(at: g)
                    return r.location == NSNotFound ? nil : ns.substring(with: r)
                }
                guard let day = group(2).flatMap(Int.init), (1...31).contains(day) else { continue }
                let month: String
                var year = ""
                if i == 0 {
                    guard let mo = group(3).flatMap(Int.init), (1...12).contains(mo) else { continue }
                    month = months[mo - 1]
                    if let y = group(4) { year = " " + (y.count == 2 ? "20" + y : y) }
                } else {
                    month = group(3) ?? ""
                }
                let prep = group(1)
                // Nach „am/vom/zum/dem …“ Dativ („dritten“), nach „den“/„ab“ Akkusativ – beides endet auf „-n“
                let word = ordinal(day) + (prep != nil ? "n" : "")
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                out += (prep.map { $0 + " " } ?? "") + word + " " + month + year
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            t = out
        }
        return t
    }
}
