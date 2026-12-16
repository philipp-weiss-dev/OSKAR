import AVFoundation

/// Aussprache je Sprache für eigene Stimmen: Chatterbox nimmt Aussprache und Satzmelodie aus einer muttersprachlichen
/// Vorlage und nur den Klang aus der geklonten Stimme – gegen den Akzent, wenn das Material eine andere Sprache ist.
/// Je Stimme und Sprache: automatisch (Thorsten bzw. die beste Apple-Stimme liest lokal vor) oder ein eigenes Beispiel.
extension CloneVoice {
    struct Accent: Codable, Equatable, Identifiable {
        var lang: String      // "de", "en", …
        var own: Bool         // eigenes hochgeladenes Beispiel statt automatisch
        var id: String { lang }
    }

    private var accentsFile: URL { Self.folder.appendingPathComponent(id + ".accents.json") }
    func ownAccentFile(_ lang: String) -> URL { Self.folder.appendingPathComponent("\(id).accent-\(lang).wav") }

    var accents: [Accent] {
        guard let d = try? Data(contentsOf: accentsFile) else { return [] }
        return (try? JSONDecoder().decode([Accent].self, from: d)) ?? []
    }

    private func saveAccents(_ list: [Accent]) {
        if list.isEmpty { try? FileManager.default.removeItem(at: accentsFile); return }
        try? JSONEncoder().encode(list).write(to: accentsFile, options: .atomic)
    }

    /// Sprache hinzufügen: ohne `sample` automatisch, sonst das Beispiel (wird wie Material aufbereitet).
    func addAccent(_ lang: String, sample: URL? = nil) throws {
        if let sample { _ = try Self.normalize(sample, to: ownAccentFile(lang)) }
        else { try? FileManager.default.removeItem(at: ownAccentFile(lang)) }
        saveAccents(accents.filter { $0.lang != lang } + [Accent(lang: lang, own: sample != nil)])
    }

    func removeAccent(_ lang: String) {
        try? FileManager.default.removeItem(at: ownAccentFile(lang))
        saveAccents(accents.filter { $0.lang != lang })
    }

    func removeAllAccents() { for a in accents { removeAccent(a.lang) } }

    /// Vorlage für diese Sprache – nil, wenn keine eingerichtet ist (oder die automatische noch entsteht).
    func accentReference(for lang: String) async -> URL? {
        guard let a = accents.first(where: { $0.lang == lang }) else { return nil }
        if a.own { return FileManager.default.fileExists(atPath: ownAccentFile(lang).path) ? ownAccentFile(lang) : nil }
        return await NativeAccent.reference(lang)
    }
}

enum NativeAccent {
    static let languages: [(code: String, label: String)] = [
        ("de", "Deutsch"), ("en", "Englisch"), ("fr", "Französisch"), ("es", "Spanisch"), ("it", "Italienisch"),
        ("nl", "Niederländisch"), ("pt", "Portugiesisch"), ("pl", "Polnisch"), ("tr", "Türkisch"),
    ]

    static func label(_ code: String) -> String { languages.first { $0.code == code }?.label ?? code }

    /// Ruhige Alltagssätze mit Aussage und Frage – damit die Satzmelodie typisch ist.
    private static let texts: [String: String] = [
        "de": "Guten Morgen! Heute wird es sonnig, am Nachmittag ziehen ein paar Wolken auf. Hast du schon gefrühstückt? Dann lass uns kurz besprechen, was heute ansteht.",
        "en": "Good morning! It's going to be sunny today, with a few clouds in the afternoon. Have you had breakfast yet? Then let's quickly go over what's coming up today.",
        "fr": "Bonjour ! Aujourd'hui, il va faire beau, avec quelques nuages l'après-midi. Tu as déjà pris ton petit-déjeuner ? Alors parlons rapidement de ce qui est prévu aujourd'hui.",
        "es": "¡Buenos días! Hoy va a hacer sol, y por la tarde habrá algunas nubes. ¿Ya has desayunado? Entonces repasemos rápidamente lo que tenemos para hoy.",
        "it": "Buongiorno! Oggi ci sarà il sole, nel pomeriggio arriverà qualche nuvola. Hai già fatto colazione? Allora vediamo velocemente cosa c'è in programma oggi.",
        "nl": "Goedemorgen! Vandaag wordt het zonnig, in de middag komen er wat wolken. Heb je al ontbeten? Laten we dan even doornemen wat er vandaag op het programma staat.",
        "pt": "Bom dia! Hoje vai fazer sol, e à tarde vão aparecer algumas nuvens. Já tomaste o pequeno-almoço? Então vamos ver rapidamente o que temos para hoje.",
        "pl": "Dzień dobry! Dzisiaj będzie słonecznie, po południu pojawi się kilka chmur. Jadłeś już śniadanie? To omówmy szybko, co nas dzisiaj czeka.",
        "tr": "Günaydın! Bugün hava güneşli olacak, öğleden sonra biraz bulut gelecek. Kahvaltı yaptın mı? O zaman bugün neler olduğuna kısaca bakalım.",
    ]

    static func autoFile(_ lang: String) -> URL { CloneVoice.folder.appendingPathComponent("_aussprache-\(lang).wav") }

    /// Automatische Vorlage, falls vorhanden; sonst einmal lokal erzeugen.
    static func reference(_ lang: String) async -> URL? {
        let f = autoFile(lang)
        if FileManager.default.fileExists(atPath: f.path) { return f }
        await create(lang)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    @MainActor private static var creating: Set<String> = []

    /// Deutsch liest Thorsten (falls vorhanden), sonst die beste Apple-Stimme der Sprache.
    @MainActor static func create(_ lang: String) async {
        guard let text = texts[lang], !creating.contains(lang) else { return }
        creating.insert(lang)
        defer { creating.remove(lang) }
        var buffers: [AVAudioPCMBuffer] = []
        if lang == "de", ThorstenVoice.isAvailable, let b = await ThorstenVoice.shared.synthesize(text, speed: 1.0) {
            buffers = [b]
        } else {
            buffers = await appleSpeech(text, language: lang)
        }
        guard let first = buffers.first else { return }
        do {
            let tmp = autoFile(lang).deletingPathExtension().appendingPathExtension("tmp.wav")
            let out = try AVAudioFile(forWriting: tmp, settings: first.format.settings,
                                      commonFormat: first.format.commonFormat, interleaved: first.format.isInterleaved)
            for b in buffers where b.frameLength > 0 { try out.write(from: b) }
            _ = try FileManager.default.replaceItemAt(autoFile(lang), withItemAt: tmp)
        } catch {
            #if DEBUG
            print("[OSKAR.Voice] Aussprache-Vorlage \(lang): \(error)")
            #endif
        }
    }

    @MainActor private static var synth: AVSpeechSynthesizer?

    @MainActor private static func appleSpeech(_ text: String, language: String) async -> [AVAudioPCMBuffer] {
        let locale = ["de": "de-DE", "en": "en-US", "fr": "fr-FR", "es": "es-ES", "it": "it-IT",
                      "nl": "nl-NL", "pt": "pt-PT", "pl": "pl-PL", "tr": "tr-TR"][language] ?? language
        guard let voice = SpeechOutput.bestVoice(for: locale), voice.language.hasPrefix(language) else { return [] }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        let s = AVSpeechSynthesizer()
        synth = s
        defer { synth = nil }
        return await withCheckedContinuation { c in
            var out: [AVAudioPCMBuffer] = []
            var done = false
            s.write(u) { buf in
                guard !done else { return }
                guard let pcm = buf as? AVAudioPCMBuffer, pcm.frameLength > 0 else { done = true; c.resume(returning: out); return }
                out.append(pcm)
            }
        }
    }
}
