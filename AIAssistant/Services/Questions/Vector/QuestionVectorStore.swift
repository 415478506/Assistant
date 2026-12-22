import Foundation
import ObjectBox

nonisolated enum QuestionVectorError: LocalizedError {
    case invalidDimension(expected: Int, actual: Int)
    case indexOutOfDate
    case noIndexableQuestion

    var errorDescription: String? {
        switch self {
        case let .invalidDimension(expected, actual):
            "题目向量维度应为 \(expected)，实际为 \(actual)，请重新生成索引"
        case .indexOutOfDate:
            "向量索引与当前模型或模板不一致，请重新生成索引"
        case .noIndexableQuestion:
            "题库中没有可向量化的题目文本"
        }
    }
}

/// ObjectBox 的薄封装：负责 Store 生命周期、批量写入和最近邻查询。
/// ObjectBox 的 Store 与 Box 本身线程安全，这里只保证初始化只发生一次。
nonisolated final class QuestionVectorStore: @unchecked Sendable {
    static var defaultDirectory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("RAG/questions", isDirectory: true)
    }

    private let store: Store
    private let box: Box<QuestionVector>

    /// 实体与生成绑定显式采用 nonisolated，数据库操作在调用方的隔离域执行。
    init(directory: URL = QuestionVectorStore.defaultDirectory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try Store(directoryPath: directory.path)
        box = store.box(for: QuestionVector.self)
    }

    func firstEntry() throws -> QuestionVector? {
        let query = try box.query().build()
        return try query.find(offset: 0, limit: 1).first
    }

    func count() throws -> Int {
        try box.count()
    }

    func storedQuestionIDs() throws -> Set<Int64> {
        let query = try box.query().build()
        return Set(try query.property(QuestionVector.questionID).find())
    }

    func removeAll() throws {
        try box.removeAll()
    }

    func put(_ vectors: [QuestionVector]) throws {
        try store.runInTransaction {
            try box.put(vectors)
        }
    }

    /// 余弦距离，0 表示完全一致；返回结果已按距离升序排列。
    /// 科目、章节、题型作为同一查询里的元数据条件，与最近邻一起生效。
    func nearest(to vector: [Float],
                 limit: Int,
                 subjectID: Int? = nil,
                 section: Int? = nil,
                 type: Int? = nil) throws -> [QuestionVectorHit] {
        let query = try box.query {
            var condition: QueryCondition<QuestionVector> =
                QuestionVector.vector.nearestNeighbors(queryVector: vector, maxCount: limit)
            if let subjectID {
                condition = condition && QuestionVector.subjectID == subjectID
            }
            if let section {
                condition = condition && QuestionVector.section == section
            }
            if let type {
                condition = condition && QuestionVector.type == type
            }
            return condition
        }.build()
        return try query.findWithScores().map {
            QuestionVectorHit(questionID: $0.object.questionID, distance: $0.score)
        }
    }
}

nonisolated struct QuestionVectorHit: Sendable {
    let questionID: Int64
    let distance: Double
}
