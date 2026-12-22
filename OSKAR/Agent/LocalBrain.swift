import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
#if os(macOS) && canImport(MLXFoundationModels)
import MLX
import MLXFoundationModels
import MLXLLM
import MLXLMCommon
import MLXNN
import Tokenizers
#endif

enum LocalBrainChoice: String { case apple, qwen }

#if canImport(FoundationModels)
/// Baut die Sitzungen des lokalen Modells – mit Apples Modell oder dem gewählten MLX-Modell (nur Mac, ab macOS 27).
/// Werkzeuge, Regeln und Prüfung in `LocalAgent` bleiben für beide gleich.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
enum LocalBrain {
    /// Antwortet gerade das geladene Modell statt Apples? Es liest „14:00“ richtig vor, „vierzehn“ macht es dagegen zu „vier“.
    static var isMLX: Bool {
        #if os(macOS) && canImport(MLXFoundationModels)
        if #available(macOS 27.0, *) { return MLXBrain.current != nil }
        #endif
        return false
    }

    static func session(tools: [any FoundationModels.Tool] = [], instructions: String) -> LanguageModelSession {
        #if os(macOS) && canImport(MLXFoundationModels)
        if #available(macOS 27.0, *), let model = MLXBrain.current { return LanguageModelSession(model: model, tools: tools, instructions: instructions) }
        #endif
        return LanguageModelSession(tools: tools, instructions: instructions)
    }

    /// Sitzung vorbereiten, während der Nutzer noch spricht.
    static func prewarm(_ session: LanguageModelSession, tools: [any FoundationModels.Tool], instructions: String) {
        #if os(macOS) && canImport(MLXFoundationModels)
        if #available(macOS 27.0, *), MLXBrain.current != nil { return MLXBrain.warmUp(tools: tools, instructions: instructions) }
        #endif
        session.prewarm()
    }

    static func session(tools: [any FoundationModels.Tool] = [], transcript: Transcript) -> LanguageModelSession {
        #if os(macOS) && canImport(MLXFoundationModels)
        if #available(macOS 27.0, *), let model = MLXBrain.current { return LanguageModelSession(model: model, tools: tools, transcript: transcript) }
        #endif
        return LanguageModelSession(tools: tools, transcript: transcript)
    }
}
#endif

#if os(macOS) && canImport(MLXFoundationModels)
/// Das über MLX laufende Modell aus einem Ordner auf der Platte.
@available(macOS 27.0, *)
@MainActor
enum MLXBrain {
    private static var loaded: (folder: URL, model: MLXLanguageModel)?

    /// `nil`: Apples Modell ist gewählt (oder das andere ist nicht geladen).
    static var current: MLXLanguageModel? {
        guard let folder = LocalModelStore.activeFolder else { return nil }
        if let loaded, loaded.folder == folder { return loaded.model }
        let model = MLXLanguageModel(configuration: ModelConfiguration(directory: folder),
                                     capabilities: [.guidedGeneration, .toolCalling],
                                     weightsLocation: { _ in folder },
                                     load: { _, progress in
            var context = try await loadModel(from: folder, using: FolderTokenizer(), progress: progress)
            // Beginn einer Nachricht bei Qwen und bei Gemma
            if let marker = ["<|im_start|>", "<|turn>"].lazy.compactMap({ context.tokenizer.convertTokenToId($0) }).first {
                context.model = PrefixCachingModel(context.model, marker: marker)
            }
            return ModelContainer(context: context)
        })
        loaded = (folder, model)
        return model
    }

    /// Modell laden und Anweisungen samt Werkzeugen vorab lesen, damit die erste Frage nicht darauf wartet.
    static func warmUp(tools: [any FoundationModels.Tool], instructions: String) {
        guard let model = current else { return }
        warming?.cancel()
        warming = Task {
            _ = try? await LanguageModelSession(model: model, tools: tools, instructions: instructions)
                .respond(to: "Hallo", options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1))
        }
    }
    private static var warming: Task<Void, Never>?

    /// Speicher freigeben (rund 3 GB), wenn wieder Apples Modell gewählt ist.
    static func unload() {
        guard let old = loaded?.model else { return }
        loaded = nil
        Task { await old.evict() }
    }
}

/// Merkt sich, was das Modell schon gelesen hat. Ohne das liest es Anweisungen und Werkzeuge (rund 3.000 Tokens)
/// bei jeder Runde neu – auf einem M4 mehrere Sekunden. Hier geht es beim längsten bekannten Anfang weiter.
/// Zurückspulen kann das Modell nicht (sein Gedächtnis ist zum Teil rekurrent), darum Zwischenstände an den Nachrichtengrenzen.
/// Zugriff nur unter der Sperre des `ModelContainer`.
private final class PrefixCachingModel: Module, MLXLMCommon.LanguageModel {
    private struct Snapshot { let isTalk: Bool; let tokens: [Int32]; let cache: [any KVCache] }
    let base: any MLXLMCommon.LanguageModel
    private let marker: Int32
    /// Zuletzt benutzt = hinten. Anweisungen getrennt vom Gespräch, sonst verdrängen drei Fragen die teuer gelesenen Werkzeuge.
    private var snapshots: [Snapshot] = []
    private let limit = (instructions: 3, talk: 2)

    init(_ base: any MLXLMCommon.LanguageModel, marker: Int) {
        self.base = base
        self.marker = Int32(marker)
        super.init()
    }

    var capabilities: LMModelCapabilities { base.capabilities }
    var toolCallFormat: ToolCallFormat? { base.toolCallFormat }
    var reasoningConfig: ReasoningConfig? { base.reasoningConfig }
    func prepare() throws { try base.prepare() }
    func callAsFunction(_ input: LMInput.Text, cache: [KVCache]?, state: LMOutput.State?) -> LMOutput { base(input, cache: cache, state: state) }
    func nextTokenLogits(_ input: LMInput.Text, cache: [KVCache]?, state: LMOutput.State?) -> LMOutput { base.nextTokenLogits(input, cache: cache, state: state) }
    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray { base(inputs, cache: cache) }
    func newCache(parameters: GenerateParameters?) throws -> [KVCache] { try base.newCache(parameters: parameters) }

    func prepare(_ input: LMInput, cache: [KVCache], state: LMOutput.State?, prefill: PrefillParameters) throws -> PrepareResult {
        guard state == nil, input.text.tokens.ndim == 1, !cache.isEmpty, cache.allSatisfy({ $0.state.isEmpty }) else {
            return try base.prepare(input, cache: cache, state: state, prefill: prefill)
        }
        let tokens = input.text.tokens.asArray(Int32.self)
        // Grenzen: Ende von Anweisungen samt Werkzeugen, und Beginn der Antwort (dort setzt die nächste Runde an)
        let marks = tokens.indices.filter { tokens[$0] == marker }
        var position = 0
        if let hit = snapshots.indices.filter({ snapshots[$0].tokens.count < tokens.count && tokens.starts(with: snapshots[$0].tokens) })
            .max(by: { snapshots[$0].tokens.count < snapshots[$1].tokens.count }) {
            let found = snapshots.remove(at: hit)
            snapshots.append(found)
            Self.restore(found.cache, into: cache)
            position = found.tokens.count
        }
        for cut in Set([marks.dropFirst().first, marks.last].compactMap { $0 }).sorted() where cut > position {
            while position < cut {
                try Task.checkCancellation()
                let next = min(position + prefill.resolvedStepSize(), cut)
                _ = base(LMInput.Text(tokens: MLXArray(Array(tokens[position..<next]))[.newAxis]), cache: cache, state: nil)
                eval(cache)
                position = next
            }
            let copy = cache.map { $0.copy() }
            eval(copy)
            let isTalk = cut != marks.dropFirst().first
            snapshots.append(Snapshot(isTalk: isTalk, tokens: Array(tokens[..<cut]), cache: copy))
            let same = snapshots.indices.filter { snapshots[$0].isTalk == isTalk }
            if same.count > (isTalk ? limit.talk : limit.instructions) { snapshots.remove(at: same[0]) }
        }
        return try base.prepare(LMInput(tokens: MLXArray(Array(tokens[position...]))), cache: cache, state: nil, prefill: prefill)
    }

    private static func restore(_ saved: [any KVCache], into cache: [any KVCache]) {
        for (var target, source) in zip(cache, saved) {
            let source = source.copy()
            target.state = source.state
            if target.metaState != source.metaState { target.metaState = source.metaState }
            (target as? BaseKVCache)?.offset = source.offset
        }
    }
}

/// Tokenizer aus dem Modellordner – ohne Netz.
private struct FolderTokenizer: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        Bridge(base: try await AutoTokenizer.from(modelFolder: directory))
    }

    private struct Bridge: MLXLMCommon.Tokenizer {
        let base: any Tokenizers.Tokenizer
        func encode(text: String, addSpecialTokens: Bool) -> [Int] { base.encode(text: text, addSpecialTokens: addSpecialTokens) }
        func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { base.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
        func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
        func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }
        var bosToken: String? { base.bosToken }
        var eosToken: String? { base.eosToken }
        var unknownToken: String? { base.unknownToken }
        func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) throws -> [Int] {
            do { return try base.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
            catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
        }
    }
}
#endif
