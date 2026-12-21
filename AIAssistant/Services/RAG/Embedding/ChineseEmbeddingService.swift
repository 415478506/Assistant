import Foundation
import NaturalLanguage

nonisolated struct EmbeddingPreview: Sendable {
    let modelIdentifier: String
    let revision: Int
    let vector: [Double]
    var text: String? = nil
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

    /// 只检查，不自动下载。
    func hasAssets() throws -> Bool {
        try getModel().hasAvailableAssets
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

    func embed(_ text: String) throws -> EmbeddingPreview {
        let model = try getModel()
        guard model.hasAvailableAssets else { throw EmbeddingError.assetsUnavailable }
        try model.load()
        defer { model.unload() }
        var sum = [Double](repeating: 0, count: model.dimension)
        var count = 0
        // 使用较小的子窗口；达到 token 上限时递归拆分，避免长片段末尾被静默截断。
        for part in TextChunker.split(text, chunkSize: 100, overlap: 0) {
            try Task.checkCancellation()
            try accumulate(part, model: model, sum: &sum, count: &count)
        }
        guard count > 0 else { throw EmbeddingError.emptyVector }
        let vector = try EmbeddingMath.normalized(sum.map { $0 / Double(count) })
        return EmbeddingPreview(modelIdentifier: model.modelIdentifier, revision: model.revision, vector: vector, text: text)
    }

    func isCompatible(_ index: DocumentVectorIndex) throws -> Bool {
        let model = try getModel()
        return index.modelIdentifier == model.modelIdentifier && index.revision == model.revision
            && index.dimension == model.dimension && index.algorithm == DocumentVectorIndex.currentAlgorithm
    }

    func search(_ query: String, index: DocumentVectorIndex, document: ImportedDocument) throws -> [DocumentSearchHit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 2000 else { throw DocumentSearchError.invalidQuery }
        try Task.checkCancellation()
        try index.validate(for: document)
        guard try isCompatible(index) else { throw VectorIndexError.incompatible }
        let preview = try embed(query)
        return try DocumentRetriever.rank(query: preview, index: index, document: document)
    }

    func buildIndex(for document: ImportedDocument, progress: @Sendable (Int) async -> Void) async throws -> DocumentVectorIndex {
        var entries: [DocumentVectorIndex.Entry] = []
        var first: EmbeddingPreview?
        for chunk in document.chunks {
            try Task.checkCancellation()
            let preview = try embed(chunk.text)
            if let first {
                guard preview.modelIdentifier == first.modelIdentifier, preview.revision == first.revision,
                      preview.vector.count == first.vector.count else { throw VectorIndexError.incompatible }
            } else { first = preview }
            entries.append(.init(chunkID: chunk.id, text: chunk.text, vector: preview.vector))
            await progress(entries.count)
        }
        try Task.checkCancellation()
        guard let first else { throw EmbeddingError.emptyVector }
        let index = DocumentVectorIndex(version: 1, documentID: document.id,
            modelIdentifier: first.modelIdentifier, revision: first.revision,
            algorithm: DocumentVectorIndex.currentAlgorithm, dimension: first.vector.count, entries: entries)
        try index.validate(for: document)
        return index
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
