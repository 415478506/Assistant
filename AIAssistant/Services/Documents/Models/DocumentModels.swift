import Foundation

nonisolated struct ImportedDocument: Identifiable, Codable, Sendable {
    let id: UUID
    let name: String
    let characterCount: Int
    let chunks: [DocumentChunk]
}

nonisolated struct DocumentChunk: Identifiable, Codable, Sendable {
    let id: UUID
    let documentID: UUID
    let index: Int
    let text: String
}
