import Foundation

/// 题库的统一查询入口：结构化查询走 GRDB，语义召回走 ObjectBox 向量索引。
nonisolated final class QuestionRepository: Sendable {
    typealias Match = QuestionVectorService.Match
    typealias SyncResult = QuestionVectorService.SyncResult

    private let database: QuestionDatabase
    private let vectors: QuestionVectorService

    @MainActor private static var sharedRepository: QuestionRepository?

    init(database: QuestionDatabase, vectors: QuestionVectorService) {
        self.database = database
        self.vectors = vectors
    }

    /// 打开 App 包内题库和默认向量库。
    @MainActor
    static func live() throws -> QuestionRepository {
        QuestionRepository(database: try QuestionDatabase.bundled(),
                           vectors: try QuestionVectorService.live())
    }

    /// 进程内共享实例：同一个 ObjectBox 目录只打开一次。
    @MainActor
    static func shared() throws -> QuestionRepository {
        if let sharedRepository { return sharedRepository }
        let repository = try live()
        sharedRepository = repository
        return repository
    }

    // MARK: - 结构化查询

    func question(id: Int64) throws -> Question? {
        try database.question(id: id)
    }

    func questions(subject: Question.Subject? = nil,
                   section: Int? = nil,
                   kind: Question.Kind? = nil,
                   pointID: String? = nil,
                   keyword: String? = nil,
                   limit: Int = 50,
                   offset: Int = 0) throws -> [Question] {
        try database.questions(subject: subject, section: section, kind: kind,
                               pointID: pointID, keyword: keyword, limit: limit, offset: offset)
    }

    func questionCount(subject: Question.Subject? = nil,
                       section: Int? = nil,
                       kind: Question.Kind? = nil,
                       pointID: String? = nil,
                       keyword: String? = nil) throws -> Int {
        try database.questionCount(subject: subject, section: section, kind: kind,
                                   pointID: pointID, keyword: keyword)
    }

    func sections() throws -> [QuestionSection] {
        try database.sections()
    }

    /// 随机抽题，供出题工具使用。
    func randomQuestions(count: Int,
                         subject: Question.Subject? = nil,
                         section: Int? = nil,
                         kind: Question.Kind? = nil) throws -> [Question] {
        try database.randomQuestions(count: count, subject: subject, section: section, kind: kind)
    }

    // MARK: - 向量检索

    /// 语义召回，距离越小越相关；科目、章节、题型会与最近邻在同一个 ObjectBox 查询里生效。
    func search(_ query: String,
                subject: Question.Subject? = nil,
                kind: Question.Kind? = nil,
                topK: Int = RAGConfiguration.topK,
                maxDistance: Double = RAGConfiguration.maxDistance) async throws -> [Match] {
        let sections = (try? database.sections()) ?? []
        let section = SectionMatcher.resolve(query, sections: sections)
        let result = try await vectors.search(query, subject: subject, section: section, kind: kind,
                                                      topK: topK, maxDistance: maxDistance)
        await RecallLog.append(query: query, matches: result)
        return result
    }

    // MARK: - 向量索引

    /// 准备嵌入模型资源，缺失时由系统下载。
    func prepareEmbedding() async throws {
        try await vectors.prepareEmbedding()
    }

    /// 索引指纹，用于判断本次启动是否还需要同步。
    func indexSignature() async throws -> String {
        try await vectors.indexSignature()
    }

    func indexedQuestionCount() async throws -> Int {
        try await vectors.indexedQuestionCount()
    }

    func synchronizeIndex(pageSize: Int = 200,
                          progress: @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> SyncResult {
        try await vectors.synchronize(pageSize: pageSize, progress: progress)
    }
}
