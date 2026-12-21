import Foundation

/// ObjectBox 可替换此协议的实现，页面和模型向量化逻辑无需改变。
nonisolated protocol VectorIndexRepository: Sendable {
    func loadAll() async throws -> [DocumentVectorIndex]
    func save(_ index: DocumentVectorIndex, for document: ImportedDocument) async throws
    func delete(documentID: UUID) async throws
    /// nil 搜索全部文档，空数组不搜索任何文档。
    func search(query: EmbeddingPreview, documentIDs: [UUID]?, topK: Int) async throws -> [DocumentSearchHit]
}

extension VectorIndexRepository {
    func load() async throws -> DocumentVectorIndex? { try await loadAll().first }
    func search(query: EmbeddingPreview, documentID: UUID, topK: Int) async throws -> [DocumentSearchHit] {
        try await search(query: query, documentIDs: [documentID], topK: topK)
    }
}
