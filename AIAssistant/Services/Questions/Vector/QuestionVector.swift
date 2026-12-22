import Foundation
import ObjectBox

/// ObjectBox 里的一道题的向量记录。
/// 题目正文仍由 GRDB 提供，这里只保存向量和检索需要的轻量元数据。
// objectbox: entity
nonisolated final class QuestionVector {
    /// HNSW 索引维度，必须与 `NLContextualEmbedding` 中文模型的 dimension 一致。
    static let vectorDimensions = 512

    var id: Id = 0
    var questionID: Int64 = 0
    var type: Int = 0
    var subjectID: Int = 0
    var section: Int = 0
    var pointID: String?
    var modelIdentifier: String = ""
    var revision: Int = 0
    var algorithm: String = ""

    // objectbox:hnswIndex: dimensions=512, distanceType="cosine"
    var vector: [Float]?

    init() {}

    convenience init(question: Question, embedding: EmbeddingPreview, algorithm: String) {
        self.init()
        questionID = question.id
        type = question.type ?? 0
        subjectID = question.subjectID ?? 0
        section = question.section ?? 0
        pointID = question.pointID
        modelIdentifier = embedding.modelIdentifier
        revision = embedding.revision
        self.algorithm = algorithm
        vector = embedding.vector.map(Float.init)
    }
}
