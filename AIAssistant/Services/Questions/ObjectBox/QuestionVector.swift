import Foundation
import ObjectBox

/// ObjectBox 里的一条向量记录。
/// 改造后一条记录代表「一段文本」，可能被多道题共用，成员列表存在 `members` 里。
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

    /// 共享本向量的全部题目，格式 `"题id:地区:题型"`，逗号分隔。
    /// 单成员时也写成同样格式，读取侧无需分支。
    var members: String = ""

    // objectbox:hnswIndex: dimensions=512, distanceType="cosine"
    var vector: [Float]?

    init() {}

    /// 由题目直接构造（保留给旧调用路径）。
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

    /// 由组的代表值构造；`members` 由调用方随后补齐。
    convenience init(questionID: Int64, type: Int, section: Int) {
        self.init()
        self.questionID = questionID
        self.type = type
        self.section = section
    }
}
