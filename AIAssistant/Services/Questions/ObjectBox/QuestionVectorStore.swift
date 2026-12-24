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

    func removeAll() throws {
        try box.removeAll()
    }

    func put(_ vectors: [QuestionVector]) throws {
        try store.runInTransaction {
            try box.put(vectors)
        }
    }

    /// 余弦距离，0 表示完全一致；返回结果已按距离升序排列。
    ///
    /// 改造后一条向量代表一组地区副本，`subjectID` / `section` / `type` 只是组代表值，
    /// 不能再拿来下推过滤——按「郑州」过滤会把只存在于全国卷的题整组剔除。
    /// 地区选择改由上层 `pick` 在展开时完成。
    func nearest(to vector: [Float], limit: Int) throws -> [QuestionVectorHit] {
        let query = try box.query {
            let condition: QueryCondition<QuestionVector> =
                QuestionVector.vector.nearestNeighbors(queryVector: vector, maxCount: limit)
            return condition
        }.build()
        return try query.findWithScores().map {
            QuestionVectorHit(questionID: $0.object.questionID,
                              members: $0.object.members,
                              distance: $0.score)
        }
    }
}

nonisolated struct QuestionVectorHit: Sendable {
    let questionID: Int64
    /// 共享本向量的全部题目，格式 `"题id:地区:题型"`，逗号分隔。
    let members: String
    let distance: Double
}
