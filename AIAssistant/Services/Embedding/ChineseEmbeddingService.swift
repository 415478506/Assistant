import Foundation
import CoreML

nonisolated struct EmbeddingPreview: Sendable {
    let modelIdentifier: String
    let revision: Int
    let vector: [Double]
}

/// 只描述模型身份，不包含向量，用于判断已有索引是否还能复用。
nonisolated struct EmbeddingSignature: Sendable, Equatable {
    let modelIdentifier: String
    let revision: Int
    let dimension: Int
}

nonisolated enum EmbeddingError: LocalizedError {
    case unsupported
    case assetsUnavailable
    case emptyVector
    case tokenizerUnavailable
    case modelOutputInvalid

    var errorDescription: String? {
        switch self {
        case .unsupported: "当前设备无法加载本地向量模型"
        case .assetsUnavailable: "本地向量模型缺失，请确认 BgeSmallZh.mlmodelc 已打包进 App"
        case .emptyVector: "未能生成有效向量，请检查片段是否包含可识别文本"
        case .tokenizerUnavailable: "词表 vocab.txt 缺失或格式不符"
        case .modelOutputInvalid: "模型输出维度与预期不一致"
        }
    }
}

/// 本地检索向量：BAAI/bge-small-zh-v1.5（Core ML 版，固定 shape [1,192]）。
///
/// 与系统 NLContextualEmbedding 的差别不止是模型：
/// - 系统模型随 iOS 升级 revision 变化，整套索引会失效；打进包的模型永远固定。
/// - bge 是对比学习为检索训的，取 CLS 向量；系统模型是上下文表征，必须自己 mean pooling。
/// - bge 必须先做 L2 归一化，否则内积检索会出现长度偏差。
actor ChineseEmbeddingService {
    /// 固定身份字符串：换模型或改 pooling 方式时递增 revision，让索引自动重建。
    private static let modelName = "bge-small-zh-v1.5-cls"
    private static let revision = 1
    private static let dimension = 512
    /// 模型固化了输入长度，必须精确匹配，不能按桶 pad 或动态伸缩。
    private static let fixedLength = 192
    /// 预留 [CLS] 与 [SEP] 两个位置。
    private static let maxTokens = 190

    private var model: MLModel?
    private var tokenizer: WordPieceTokenizer?

    private func getModel() throws -> MLModel {
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "BgeSmallZh", withExtension: "mlmodelc") else {
            throw EmbeddingError.assetsUnavailable
        }
        let configuration = MLModelConfiguration()
        // 固定 shape 模型在 ANE 上表现最好；有算子不支持时会自动回落 CPU。
        configuration.computeUnits = .cpuAndNeuralEngine
        let model = try MLModel(contentsOf: url, configuration: configuration)
        self.model = model
        return model
    }

    private func getTokenizer() throws -> WordPieceTokenizer {
        if let tokenizer { return tokenizer }
        guard let url = Bundle.main.url(forResource: "vocab", withExtension: "txt") else {
            throw EmbeddingError.tokenizerUnavailable
        }
        let tokenizer = try WordPieceTokenizer(vocabURL: url)
        self.tokenizer = tokenizer
        return tokenizer
    }

    /// 由页面按钮显式触发。本地模型不需要下载资源，只验证能否加载并跑通一次推理。
    func prepare() async throws {
        let model = try getModel()
        _ = try getTokenizer()
        // 跑一次最小预测，把首次加载开销挡在用户提问之前。
        let input = try makeInput(ids: [101, 102])
        _ = try await model.prediction(from: input)
    }

    /// 只读取模型元信息，不加载推理。
    func signature() throws -> EmbeddingSignature {
        EmbeddingSignature(modelIdentifier: Self.modelName,
                           revision: Self.revision,
                           dimension: Self.dimension)
    }

    func embed(_ text: String) throws -> EmbeddingPreview {
        let model = try getModel()
        let tokenizer = try getTokenizer()
        return try preview(for: text, model: model, tokenizer: tokenizer)
    }

    /// 批量向量化：模型只加载一次，供离线召回评估使用。
    func embedAll(_ texts: [String]) throws -> [EmbeddingPreview] {
        let model = try getModel()
        let tokenizer = try getTokenizer()
        return try texts.map { try preview(for: $0, model: model, tokenizer: tokenizer) }
    }

    private func preview(for text: String,
                         model: MLModel,
                         tokenizer: WordPieceTokenizer) throws -> EmbeddingPreview {
        try Task.checkCancellation()
        // bge 是单向量检索模型，只取 [CLS]，不做多片段累加；
        // 超长文本由 tokenizer 截断到 maxTokens，与 bge 原生的 512 上限行为一致。
        let encoded = tokenizer.encode(text, maxLength: Self.maxTokens)
        guard !encoded.ids.isEmpty else { throw EmbeddingError.emptyVector }

        let input = try makeInput(ids: encoded.ids, mask: encoded.mask)
        let output = try model.prediction(from: input)
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue else {
            throw EmbeddingError.modelOutputInvalid
        }
        guard array.count == Self.dimension else {
            throw EmbeddingError.modelOutputInvalid
        }

        var vector = [Double](repeating: 0, count: Self.dimension)
        for index in 0..<Self.dimension {
            // 逐元素取比绑指针安全：Core ML 不保证输出是连续存储。
            vector[index] = array[[0, NSNumber(value: index)]].doubleValue
        }

        // bge 用余弦训练，必须归一化：否则模长会变成未定义的长度偏差。
        return EmbeddingPreview(modelIdentifier: Self.modelName,
                                revision: Self.revision,
                                vector: try EmbeddingMath.normalized(vector))
    }

    private func makeInput(ids: [Int32], mask: [Int32]? = nil) throws -> MLFeatureProvider {
        let length = Self.fixedLength
        let idsArray = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
        let maskArray = try MLMultiArray(shape: [1, NSNumber(value: length)], dataType: .int32)
        let masks = mask ?? [Int32](repeating: 1, count: ids.count)

        // 固定 shape 模型不做自适应：不足补 PAD(0) 且 mask 置 0，超出直接截断。
        for index in 0..<length {
            idsArray[[0, NSNumber(value: index)]] =
                NSNumber(value: index < ids.count ? ids[index] : 0)
            maskArray[[0, NSNumber(value: index)]] =
                NSNumber(value: index < masks.count ? masks[index] : 0)
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: idsArray),
            "attention_mask": MLFeatureValue(multiArray: maskArray),
        ])
    }
}

/// BERT WordPiece 分词，对齐 transformers 的 BertTokenizer（do_lower_case=true）。
///
/// 中文在 BERT 词表里是逐字成 token，所以这里不做分词，只做「CJK 逐字拆分 + 英文子词」。
nonisolated struct WordPieceTokenizer: Sendable {
    private let vocab: [String: Int32]
    private let clsID: Int32
    private let sepID: Int32
    private let unkID: Int32
    private let maxCharsPerWord = 100

    init(vocabURL: URL) throws {
        let text = try String(contentsOf: vocabURL, encoding: .utf8)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // BERT 词表末尾通常带换行，split 会多出一个空串，必须去掉否则 id 整体错位。
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        guard !lines.isEmpty else { throw EmbeddingError.tokenizerUnavailable }

        var map: [String: Int32] = [:]
        map.reserveCapacity(lines.count)
        for (index, token) in lines.enumerated() {
            map[token.replacingOccurrences(of: "\r", with: "")] = Int32(index)
        }
        vocab = map
        unkID = map["[UNK]"] ?? 100
        clsID = map["[CLS]"] ?? 101
        sepID = map["[SEP]"] ?? 102
    }

    func encode(_ text: String, maxLength: Int) -> (ids: [Int32], mask: [Int32]) {
        var ids: [Int32] = [clsID]
        let budget = max(0, maxLength - 2)   // 预留 [CLS] 与 [SEP]

        for word in basicTokens(in: text) {
            for piece in wordPieces(word) {
                guard ids.count - 1 < budget else { break }
                ids.append(vocab[piece] ?? unkID)
            }
            if ids.count - 1 >= budget { break }
        }
        ids.append(sepID)
        return (ids, [Int32](repeating: 1, count: ids.count))
    }

    /// BERT BasicTokenizer 的简化版：控制字符清理 → CJK 逐字加空格 → 小写 → 标点分离。
    private func basicTokens(in text: String) -> [String] {
        var cleaned = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0 || scalar.value == 0xFFFD { continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) {
                cleaned.append(" ")
            } else {
                cleaned.append(scalar)
            }
        }

        var spaced = String.UnicodeScalarView()
        for scalar in cleaned {
            if Self.isCJK(scalar) {
                spaced.append(" ")
                spaced.append(scalar)
                spaced.append(" ")
            } else {
                spaced.append(scalar)
            }
        }

        var tokens: [String] = []
        for piece in String(spaced).lowercased().split(separator: " ", omittingEmptySubsequences: true) {
            tokens.append(contentsOf: splitPunctuation(String(piece)))
        }
        return tokens
    }

    /// 标点单独成 token，bge 词表里标点都是独立条目。
    private func splitPunctuation(_ token: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in token {
            if Self.isPunctuation(character) {
                if !current.isEmpty { result.append(current); current = "" }
                result.append(String(character))
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// 贪心最长匹配：先试整个词，不行就去尾加 ## 继续试。
    private func wordPieces(_ word: String) -> [String] {
        if word.count > maxCharsPerWord { return ["[UNK]"] }
        var pieces: [String] = []
        var start = word.startIndex
        while start < word.endIndex {
            var end = word.endIndex
            var matched: String?
            while start < end {
                var candidate = String(word[start..<end])
                if start != word.startIndex { candidate = "##" + candidate }
                if vocab[candidate] != nil { matched = candidate; break }
                end = word.index(before: end)
            }
            guard let piece = matched else { return ["[UNK]"] }
            pieces.append(piece)
            start = end
        }
        return pieces
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0x3040...0x30FF).contains(value)
    }

    private static func isPunctuation(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        if (0x21...0x2F).contains(value) || (0x3A...0x40).contains(value)
            || (0x5B...0x60).contains(value) || (0x7B...0x7E).contains(value) {
            return true
        }
        return (0x3000...0x303F).contains(value) || (0xFF00...0xFFEF).contains(value)
    }
}

nonisolated enum EmbeddingMath {
    
    static func normalized(_ vector: [Double]) throws -> [Double] {
        guard !vector.isEmpty else { throw EmbeddingError.emptyVector }
        guard vector.allSatisfy(\.isFinite) else { throw EmbeddingError.emptyVector }

        let squaredSum = vector.reduce(0) { $0 + $1 * $1 }
        guard squaredSum.isFinite else { throw EmbeddingError.emptyVector }

        let norm = squaredSum.squareRoot()
        guard norm > 0 else { throw EmbeddingError.emptyVector }

        return vector.map { $0 / norm }
    }
}
