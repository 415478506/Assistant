import Foundation
import NaturalLanguage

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

    var errorDescription: String? {
        switch self {
        case .unsupported: "此设备没有可用的中文上下文向量模型"
        case .assetsUnavailable: "中文模型资源尚不可用，请联网后重试准备模型"
        case .emptyVector: "未能生成有效向量，请检查片段是否包含可识别文本"
        }
    }
}

/// NaturalLanguage 与 SystemLanguageModel 是不同接口；实际资源可用性以设备检查为准。
/// 此处用 token 平均池化演示文本向量，不等同于专门训练过的检索模型。
actor ChineseEmbeddingService {
    private var model: NLContextualEmbedding?

    private func getModel() throws -> NLContextualEmbedding {
        if let model { return model }
        guard let model = NLContextualEmbedding(language: .simplifiedChinese) else {
            throw EmbeddingError.unsupported
        }
        self.model = model
        return model
    }

    /// 由页面按钮显式触发。资源已在本机时不会重复请求下载。
    func prepare() async throws {
        let model = try getModel()
        if !model.hasAvailableAssets {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                model.requestAssets { result, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if result == .available {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: EmbeddingError.assetsUnavailable)
                    }
                }
            }
        }
        guard model.hasAvailableAssets else { throw EmbeddingError.assetsUnavailable }
        try model.load()
        model.unload()
    }

    /// 只读取模型元信息，不加载模型资源。
    func signature() throws -> EmbeddingSignature {
        let model = try getModel()
        return EmbeddingSignature(modelIdentifier: model.modelIdentifier,
                                  revision: model.revision, dimension: model.dimension)
    }

    func embed(_ text: String) throws -> EmbeddingPreview {
        let model = try getModel()
        guard model.hasAvailableAssets else { throw EmbeddingError.assetsUnavailable }
        try model.load()
        defer { model.unload() }
        return try preview(for: text, model: model)
    }

    /// 批量向量化：模型只加载一次，供离线召回评估使用。
    func embedAll(_ texts: [String]) throws -> [EmbeddingPreview] {
        let model = try getModel()
        guard model.hasAvailableAssets else { throw EmbeddingError.assetsUnavailable }
        try model.load()
        defer { model.unload() }
        return try texts.map { try preview(for: $0, model: model) }
    }

    private func preview(for text: String, model: NLContextualEmbedding) throws -> EmbeddingPreview {
        var sum = [Double](repeating: 0, count: model.dimension)
        var count = 0
        // 使用较小的子窗口；达到 token 上限时递归拆分，避免长片段末尾被静默截断。
        for part in TextChunker.split(text, chunkSize: 100, overlap: 0) {
            try Task.checkCancellation()
            try accumulate(part, model: model, sum: &sum, count: &count)
        }
        guard count > 0 else { throw EmbeddingError.emptyVector }
        let vector = try EmbeddingMath.normalized(sum.map { $0 / Double(count) })
        return EmbeddingPreview(modelIdentifier: model.modelIdentifier, revision: model.revision, vector: vector)
    }

    private func accumulate(_ text: String, model: NLContextualEmbedding, sum: inout [Double], count: inout Int) throws {
        let result = try model.embeddingResult(for: text, language: .simplifiedChinese)
        if result.sequenceLength >= model.maximumSequenceLength {
            guard text.count > 1 else { throw EmbeddingError.emptyVector }
            let middle = text.index(text.startIndex, offsetBy: text.count / 2)
            try accumulate(String(text[..<middle]), model: model, sum: &sum, count: &count)
            try accumulate(String(text[middle...]), model: model, sum: &sum, count: &count)
            return
        }
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            guard vector.count == sum.count else { return false }
            for index in vector.indices { sum[index] += vector[index] }
            count += 1
            return true
        }
    }
}

nonisolated enum EmbeddingMath {
    static func normalized(_ vector: [Double]) throws -> [Double] {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0, vector.allSatisfy(\.isFinite) else {
            throw EmbeddingError.emptyVector
        }
        return vector.map { $0 / norm }
    }
}
