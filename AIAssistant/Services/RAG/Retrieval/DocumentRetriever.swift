import Foundation

nonisolated struct DocumentSearchHit: Identifiable, Sendable {
    let id: UUID
    let chunkIndex: Int
    let documentName: String
    let text: String
    let score: Double
    var documentID: UUID? = nil
}

nonisolated enum DocumentSearchError: LocalizedError {
    case invalidQuery
    var errorDescription: String? { "请输入 1–2000 字符的问题" }
}

nonisolated enum DocumentRetriever {
    /// 文档和查询必须使用相同模型、版本、池化算法；验证后的向量已归一化。
    static func rank(query: EmbeddingPreview, index: DocumentVectorIndex,
                     document: ImportedDocument, topK: Int = 3) throws -> [DocumentSearchHit] {
        try index.validate(for: document)
        guard topK > 0, query.modelIdentifier == index.modelIdentifier,
              query.revision == index.revision, query.vector.count == index.dimension else {
            throw VectorIndexError.incompatible
        }
        let queryVector = try EmbeddingMath.normalized(query.vector)
        var hits: [DocumentSearchHit] = []
        for (position, entry) in index.entries.enumerated() {
            try Task.checkCancellation()
            // cosine(a,b) = dot(a,b)，因为 a 和 b 的 L2 长度均为 1。
            let dot = zip(queryVector, entry.vector).reduce(0) { $0 + $1.0 * $1.1 }
            hits.append(.init(id: entry.chunkID, chunkIndex: position, documentName: document.name,
                              text: entry.text, score: max(-1, min(1, dot)), documentID: document.id))
        }
        return Array(hits.sorted { preferred($0, over: $1, query: query.text) }.prefix(topK))
    }
    static func preferred(_ left: DocumentSearchHit, over right: DocumentSearchHit, query: String?) -> Bool {
        let a = left.score + MarkdownEvidence.keywordBonus(text: left.text, query: query)
        let b = right.score + MarkdownEvidence.keywordBonus(text: right.text, query: query)
        if a != b { return a > b }
        let leftID = left.documentID?.uuidString ?? ""
        let rightID = right.documentID?.uuidString ?? ""
        return leftID == rightID ? left.chunkIndex < right.chunkIndex : leftID < rightID
    }

}
