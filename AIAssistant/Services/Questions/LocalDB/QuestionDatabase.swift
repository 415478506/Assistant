import Foundation
import GRDB

/// 题库（`question_simple` 表）的查询入口。
/// 所有查询都交给 `DatabaseQueue` 串行执行，可安全地在任意线程 / Task 中调用。
nonisolated final class QuestionDatabase: Sendable {
    static let tableName = "question_simple"
    static let databaseFileName = "prepare_db"

    private let dbQueue: DatabaseQueue

    /// - parameter readonly: 题库作为 App 资源时保持只读，避免向 App 包内写入 WAL 文件。
    init(url: URL, readonly: Bool = true) throws {
        var configuration = Configuration()
        configuration.readonly = readonly
        dbQueue = try DatabaseQueue(path: url.path, configuration: configuration)
    }

    /// 打开 App 包内的 `prepare_db.db`。
    static func bundled() throws -> QuestionDatabase {
        guard let url = bundleDatabaseURL() else { throw QuestionDatabaseError.missingDatabase }
        return try QuestionDatabase(url: url)
    }

    // MARK: - 基础查询

    func questionCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(Self.tableName)") ?? 0
        }
    }

    /// 题库内容指纹：题目数量与最大主键，用于判断向量索引是否还能复用。
    func questionFingerprint() throws -> String {
        try dbQueue.read { db in
            let row = try Row.fetchOne(
                db, sql: "SELECT COUNT(*) AS total, IFNULL(MAX(_id), 0) AS lastID FROM \(Self.tableName)")
            guard let row else { return "0-0" }
            let total: Int64 = row["total"]
            let lastID: Int64 = row["lastID"]
            return "\(total)-\(lastID)"
        }
    }

    func question(id: Int64) throws -> Question? {
        try dbQueue.read { db in
            try Question.fetchOne(db, sql: "SELECT * FROM \(Self.tableName) WHERE _id = ?", arguments: [id])
        }
    }

    func questions(ids: [Int64]) throws -> [Question] {
        guard !ids.isEmpty else { return [] }
        let placeholders = String(repeating: "?,", count: ids.count).dropLast()
        let sql = "SELECT * FROM \(Self.tableName) WHERE _id IN (\(placeholders)) ORDER BY _id"
        return try dbQueue.read { db in
            try Question.fetchAll(db, sql: sql, arguments: StatementArguments(ids))
        }
    }

    // MARK: - 条件筛选

    func questions(
        subject: Question.Subject? = nil,
        section: Int? = nil,
        kind: Question.Kind? = nil,
        pointID: String? = nil,
        keyword: String? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) throws -> [Question] {
        let filter = Self.makeFilter(
            subject: subject, section: section, kind: kind, pointID: pointID, keyword: keyword)
        let sql = """
            SELECT * FROM \(Self.tableName)\(filter.whereClause)
            ORDER BY _id
            LIMIT ? OFFSET ?
            """
        var arguments = filter.arguments
        arguments += [max(0, limit), max(0, offset)]
        return try dbQueue.read { db in
            try Question.fetchAll(db, sql: sql, arguments: arguments)
        }
    }

    func questionCount(
        subject: Question.Subject? = nil,
        section: Int? = nil,
        kind: Question.Kind? = nil,
        pointID: String? = nil,
        keyword: String? = nil
    ) throws -> Int {
        let filter = Self.makeFilter(
            subject: subject, section: section, kind: kind, pointID: pointID, keyword: keyword)
        let sql = "SELECT COUNT(*) FROM \(Self.tableName)\(filter.whereClause)"
        return try dbQueue.read { db in
            try Int.fetchOne(db, sql: sql, arguments: filter.arguments) ?? 0
        }
    }

    /// 随机抽题，常用于模拟考试。
    func randomQuestions(
        count: Int,
        subject: Question.Subject? = nil,
        section: Int? = nil,
        kind: Question.Kind? = nil
    ) throws -> [Question] {
        let filter = Self.makeFilter(
            subject: subject, section: section, kind: kind, pointID: nil, keyword: nil)
        let sql = """
            SELECT * FROM \(Self.tableName)\(filter.whereClause)
            ORDER BY RANDOM()
            LIMIT ?
            """
        var arguments = filter.arguments
        arguments += [max(0, count)]
        return try dbQueue.read { db in
            try Question.fetchAll(db, sql: sql, arguments: arguments)
        }
    }

    /// 按知识点（`point_id`）批量取题，供 RAG 检索拼接参考资料。
    func questions(pointIDs: [String], limit: Int = 50) throws -> [Question] {
        let pointIDs = Array(Set(pointIDs)).filter { !$0.isEmpty }
        guard !pointIDs.isEmpty else { return [] }
        let placeholders = String(repeating: "?,", count: pointIDs.count).dropLast()
        let sql = """
            SELECT * FROM \(Self.tableName)
            WHERE point_id IN (\(placeholders))
            ORDER BY _id
            LIMIT ?
            """
        var arguments = StatementArguments(pointIDs)
        arguments += [max(0, limit)]
        return try dbQueue.read { db in
            try Question.fetchAll(db, sql: sql, arguments: arguments)
        }
    }

    // MARK: - 章节

    func sections() throws -> [QuestionSection] {
        let sql = """
            SELECT section, section_name, COUNT(*) AS questionCount
            FROM \(Self.tableName)
            GROUP BY section, section_name
            ORDER BY section
            """
        return try dbQueue.read { db in
            try QuestionSection.fetchAll(db, sql: sql)
        }
    }

    // MARK: - 私有实现

    private struct Filter {
        var whereClause: String
        var arguments: StatementArguments
    }

    private static func makeFilter(
        subject: Question.Subject?,
        section: Int?,
        kind: Question.Kind?,
        pointID: String?,
        keyword: String?
    ) -> Filter {
        var conditions: [String] = []
        var arguments = StatementArguments()

        if let subject {
            conditions.append("kemu = ?")
            arguments += [subject.rawValue]
        }
        if let section {
            conditions.append("section = ?")
            arguments += [section]
        }
        if let kind {
            conditions.append("Type = ?")
            arguments += [kind.rawValue]
        }
        if let pointID {
            conditions.append("point_id = ?")
            arguments += [pointID]
        }
        if let keyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty {
            conditions.append("(ask LIKE ? OR explain LIKE ? OR knowledge LIKE ?)")
            let pattern = "%\(keyword)%"
            arguments += [pattern, pattern, pattern]
        }

        return Filter(
            whereClause: conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND "),
            arguments: arguments)
    }

    private static func bundleDatabaseURL() -> URL? {
        let candidates = [
            Bundle.main.url(forResource: databaseFileName, withExtension: "db"),
            Bundle.main.url(forResource: databaseFileName, withExtension: "db", subdirectory: "LocalDB"),
            Bundle.main.url(forResource: databaseFileName, withExtension: "db", subdirectory: "Services/Questions/LocalDB"),
            Bundle.main.url(forResource: databaseFileName, withExtension: "db", subdirectory: "AIAssistant/Services/Questions/LocalDB"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

nonisolated enum QuestionDatabaseError: LocalizedError {
    case missingDatabase

    var errorDescription: String? {
        switch self {
        case .missingDatabase: "未找到题库数据库 prepare_db.db，请确认它已加入 App 的 Copy Bundle Resources"
        }
    }
}
