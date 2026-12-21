import Foundation

nonisolated struct DocumentVectorIndex: Codable, Sendable {
    static let currentAlgorithm = "nl-zh-token-mean-window100-l2-v1"
    let version: Int
    let documentID: UUID
    let modelIdentifier: String
    let revision: Int
    let algorithm: String
    let dimension: Int
    let entries: [Entry]
    // 向量索引保留预览所需的来源信息，无需额外的 ImportedDocument 文件。
    var sourcePath: String? = nil
    var chunkingVersion: String? = nil
    var documentName: String? = nil
    var characterCount: Int? = nil

    func restoredDocument() throws -> ImportedDocument {
        guard let documentName, !documentName.isEmpty, let characterCount, characterCount > 0 else {
            throw VectorIndexError.incompatible
        }
        let document = ImportedDocument(id: documentID, name: documentName, characterCount: characterCount,
            chunks: entries.enumerated().map { position, entry in
                DocumentChunk(id: entry.chunkID, documentID: documentID, index: position, text: entry.text)
            })
        try validate(for: document)
        return document
    }

    struct Entry: Codable, Sendable {
        let chunkID: UUID
        let text: String
        let vector: [Double]
    }

    func validate(for document: ImportedDocument) throws {
        guard version == 1, algorithm == Self.currentAlgorithm,
              documentID == document.id, dimension > 0, !modelIdentifier.isEmpty,
              entries.count == document.chunks.count, !entries.isEmpty else {
            throw VectorIndexError.incompatible
        }
        for (entry, chunk) in zip(entries, document.chunks) {
            let norm = sqrt(entry.vector.reduce(0) { $0 + $1 * $1 })
            guard entry.chunkID == chunk.id, entry.text == chunk.text,
                  entry.vector.count == dimension, entry.vector.allSatisfy(\.isFinite),
                  abs(norm - 1) < 0.00001 else { throw VectorIndexError.incompatible }
        }
    }
}

nonisolated enum VectorIndexError: LocalizedError {
    case incompatible
    var errorDescription: String? { "向量索引与当前文档、算法或模型不匹配，请重新生成" }
}

