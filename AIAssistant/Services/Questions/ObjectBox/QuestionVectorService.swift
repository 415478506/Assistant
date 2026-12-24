import Foundation
import CryptoKit

/// 题目向量的构建与检索入口。
/// 一条向量代表一段文本，可能被多道地区副本共用；构建期按文本聚组，检索期按组展开。
actor QuestionVectorService {
    private let database: QuestionDatabase
    private let embedder: ChineseEmbeddingService
    private let store: QuestionVectorStore

    init(database: QuestionDatabase,
         embedder: ChineseEmbeddingService = ChineseEmbeddingService(),
         store: QuestionVectorStore) {
        self.database = database
        self.embedder = embedder
        self.store = store
    }

    /// 打开 App 包内题库和默认 ObjectBox 目录。
    @MainActor
    static func live() throws -> QuestionVectorService {
        QuestionVectorService(database: try QuestionDatabase.bundled(),
                              store: try QuestionVectorStore())
    }

    struct SyncResult: Sendable {
        let indexed: Int
        let skipped: Int
        let rebuilt: Bool
    }

    struct Match: Sendable {
        let question: Question
        let distance: Double
    }

    /// 组内成员：一道题在某个地区卷中的出现。
    struct Member: Sendable {
        let id: Int64
        let section: Int
        let type: Int
    }

    // MARK: - 构建

    /// 全量重建索引。
    ///
    /// 与旧版「边扫边嵌边写」不同，这里必须分三段：
    /// 组是跨页的，成员列表要等全库扫完才完整，所以先把组收齐，再嵌唯一文本，最后一次性写。
    func synchronize(pageSize: Int = 200,
                     progress: @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> SyncResult {
        let total = try database.questionCount()
        guard total > 0 else {
            debugLog("[QuestionVector] sync skipped: 题库为空")
            return SyncResult(indexed: 0, skipped: 0, rebuilt: false)
        }

        let firstPreview = try await firstEmbedding(pageSize: pageSize)
        try validate(firstPreview)

        // 模型、revision 或切法版本变化 → 全文重建；否则直接复用，避免每次启动重嵌。
        let existing = try store.firstEntry()
        let compatible = existing.map {
            $0.modelIdentifier == firstPreview.modelIdentifier
                && $0.revision == firstPreview.revision
                && $0.algorithm == QuestionEmbeddingText.algorithm
        } ?? false

        if compatible {
            let live = try store.count()
            debugLog("[QuestionVector] sync skipped: 索引与当前模型一致, vectors=\(live)")
            return SyncResult(indexed: 0, skipped: total, rebuilt: false)
        }

        try store.removeAll()

        // ── 阶段 A：只扫库分组，一次 embedding 都不调 ──────────────────
        var groupText: [String: String] = [:]        // groupID → 代表文本（组内逐字相同）
        var groupMembers: [String: [String]] = [:]   // groupID → ["题id:地区:题型", ...]
        var processed = 0
        var offset = 0
        var chunkCount = 0

        while offset < total {
            try Task.checkCancellation()
            let questions = try database.questions(limit: pageSize, offset: offset)
            if questions.isEmpty { break }
            for question in questions {
                try Task.checkCancellation()
                processed += 1

                let member = "\(question.id):\(question.section ?? 0):\(question.type ?? 0)"
                for chunk in QuestionEmbeddingText.chunks(from: question) {
                    let gid = Self.groupID(for: chunk)
                    // 组内首次出现才登记文本；后续相同文本只追加成员，不再占嵌入额度。
                    if groupText[gid] == nil { groupText[gid] = chunk }
                    groupMembers[gid, default: []].append(member)
                    chunkCount += 1
                }
                await progress(processed, total)
            }
            offset += questions.count
        }

        // 稳定顺序：每次重建写入布局一致，日志与性能才能横向对比。
        let gids = Array(groupText.keys).sorted()
        debugLog("[QuestionVector] sync start: total=\(total), chunks=\(chunkCount), "
            + "groups=\(gids.count), collapse=\(chunkCount - gids.count)")

        guard !gids.isEmpty else {
            debugLog("[QuestionVector] sync finished: 无可向量化文本")
            return SyncResult(indexed: 0, skipped: total, rebuilt: true)
        }

        // ── 阶段 B：每组只嵌一次 ────────────────────────────────────
        var vectors: [String: EmbeddingPreview] = [:]
        vectors.reserveCapacity(gids.count)

        let embedBatch = 256
        for start in stride(from: 0, to: gids.count, by: embedBatch) {
            try Task.checkCancellation()
            let slice = Array(gids[start..<min(start + embedBatch, gids.count)])
            // 唯一 embedding 入口：喂进去的是组代表文本，没有重复。
            let previews = try await embedder.embedAll(slice.map { groupText[$0]! })
            for (gid, preview) in zip(slice, previews) {
                try validate(preview)
                vectors[gid] = preview
            }
            debugLog("[QuestionVector] embedded \(min(start + embedBatch, gids.count))/\(gids.count)")
        }

        // ── 阶段 C：每组写一条，members 一次写全 ──────────────────────
        var batch: [QuestionVector] = []
        var indexed = 0

        for gid in gids {
            guard let preview = vectors[gid],
                  let members = groupMembers[gid],
                  let head = members.first else { continue }

            let parts = head.split(separator: ":", omittingEmptySubsequences: false)
            let row = QuestionVector(questionID: Int64(parts[0]) ?? 0,
                                     type: parts.count > 2 ? (Int(parts[2]) ?? 0) : 0,
                                     section: parts.count > 1 ? (Int(parts[1]) ?? 0) : 0)
            row.members = members.joined(separator: ",")
            row.modelIdentifier = preview.modelIdentifier
            row.revision = preview.revision
            row.algorithm = QuestionEmbeddingText.algorithm
            row.vector = preview.vector.map(Float.init)

            batch.append(row)
            indexed += 1
            if batch.count >= 64 {
                try store.put(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty { try store.put(batch) }

        debugLog("[QuestionVector] sync finished: vectors=\(indexed), "
            + "groups=\(gids.count), chunks=\(chunkCount)")
        return SyncResult(indexed: indexed, skipped: 0, rebuilt: true)
    }

    /// 准备嵌入模型资源，缺失时由系统下载；资源已就绪时不会重复请求。
    func prepareEmbedding() async throws {
        try await embedder.prepare()
    }

    func indexSignature() async throws -> String {
        let model = try await embedder.signature()
        return "\(model.modelIdentifier)#\(model.revision)#\(QuestionEmbeddingText.algorithm)"
    }

    func indexedQuestionCount() async throws -> Int {
        try store.count()
    }

    // MARK: - 检索

    func search(_ query: String,
                subject: Question.Subject? = nil,
                section: Int? = nil,
                kind: Question.Kind? = nil,
                topK: Int = RAGConfiguration.topK,
                maxDistance: Double = RAGConfiguration.maxDistance) async throws -> [Match] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let query = QueryNormalizer.normalize(trimmed)
        guard !query.isEmpty, topK > 0 else { return [] }
        if query != trimmed {
            debugLog("[Recall] normalized: \(trimmed) -> \(query)")
        }
        debugLog("[Recall] ----- begin: chars=\(query.count), topK=\(topK), "
            + "subject=\(subject.map { String($0.rawValue) } ?? "-"), "
            + "section=\(section.map(String.init) ?? "-"), "
            + "kind=\(kind.map { String($0.rawValue) } ?? "-") -----")

        let preview = try await embedder.embed(query)
        try validate(preview)

        guard let first = try store.firstEntry() else {
            debugLog("[Recall] ----- end: index empty -----")
            return []
        }
        guard first.modelIdentifier == preview.modelIdentifier,
              first.revision == preview.revision,
              first.algorithm == QuestionEmbeddingText.algorithm else {
            throw QuestionVectorError.indexOutOfDate
        }

        // 一条向量已代表一组地区副本，limit 就是候选组数，
        // 不再需要为「一题多片段」放大窗口（旧值 topK*64=512 会捞回上千道题）。
        let candidateCount = RAGConfiguration.candidateCount
        let hits = try store.nearest(to: preview.vector.map(Float.init), limit: candidateCount)
        debugLog("[Recall] raw hits: " + hits.map {
                    "\($0.questionID)@\(String(format: "%.4f", $0.distance))"
                }.joined(separator: ", "))
        
        debugLog("[Recall] groups=\(hits.count), requested=\(candidateCount)")

        var picked: [(id: Int64, distance: Double)] = []
        var seen = Set<Int64>()
        for hit in hits {
            guard let member = Self.pick(Self.parseMembers(hit.members), prefer: section) else { continue }
            guard seen.insert(member.id).inserted else { continue }
            picked.append((member.id, hit.distance))
        }

        let questions = try database.questions(ids: picked.map(\.id))
        let distanceByID = Dictionary(picked.map { ($0.id, $0.distance) },
                                      uniquingKeysWith: { first, _ in first })
        let matches = questions.compactMap { question in
            distanceByID[question.id].map { Match(question: question, distance: $0) }
        }

        let reranked = RecallRanking.rerank(
                matches, query: query,
                distance: { $0.distance },
                text: { Self.searchableText($0.question) })
            
        for item in reranked where item.evidenceBonus > 0 {
            print("[Recall] evidence id=\(item.element.question.id) "
                + "distance=\(String(format: "%.4f", item.distance)) "
                + "bonus=\(String(format: "%.4f", item.evidenceBonus)) "
                + "adjusted=\(String(format: "%.4f", item.adjustedDistance))")
        }

        // 阈值过滤必须用 adjustedDistance：rerank 已按证据折扣重排，
        // 若这里仍用原始距离，会把 rerank 压到后面的高距离噪音重新放回来——
        // 前 5 名被原始距离砍掉后，它刻意压下去的那条反而浮上来当第 1。
        let filtered = await RecallFilter.apply(
                to: reranked,
                maxDistance: maxDistance,
                distance: { $0.adjustedDistance },
                key: { ranked in
                    ranked.element.question.ask?
                        .components(separatedBy: .whitespacesAndNewlines).joined() ?? ""
                }
        )
            
        print("[Recall] filtered: distanceDropped=\(filtered.droppedByDistance), "
                + "duplicateDropped=\(filtered.droppedByDuplicate), maxDistance=\(maxDistance)")
        
        let limited = await filtered.elements.prefix(topK).map(\.element)
        for (rank, match) in limited.enumerated() {
            let ask = match.question.ask?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            print("[Recall] #\(rank + 1) distance=\(String(format: "%.4f", match.distance)) "
                    + "id=\(match.question.id) \(String(ask.prefix(30)))")
        }
        print("[Recall] ----- end: hits=\(limited.count) -----")
        return limited
    }

    // MARK: - 分组

    /// 整段文本算 SHA-256，取前 12 字节作为组标识。
    /// 必须整段参与哈希：只取前 N 个字符会把「驾驶机动车在道路…违反道路交通安全法」
    /// 和「驾驶机动车在道路…向左变更车道」并成一组，后者将永久无法被召回。
    /// 也不能用 `hashValue`：Swift 的 Hasher 每进程加盐，重启后同一文本得到不同标识。
    nonisolated static func groupID(for text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func parseMembers(_ raw: String) -> [Member] {
        raw.split(separator: ",").compactMap { item in
            let fields = item.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count >= 3,
                  let id = Int64(fields[0]),
                  let section = Int(fields[1]),
                  let type = Int(fields[2]) else { return nil }
            return Member(id: id, section: section, type: type)
        }
    }

    /// 一组地区副本里选唯一代表：指定地区 → 全国卷 → 组内第一条。
    nonisolated static func pick(_ members: [Member], prefer section: Int?) -> Member? {
        if let section, let hit = members.first(where: { $0.section == section }) { return hit }
        if let national = members.first(where: { $0.section == 0 }) { return national }
        return members.first
    }

    // MARK: - 私有

    private func firstEmbedding(pageSize: Int) async throws -> EmbeddingPreview {
        var offset = 0
        while true {
            let questions = try database.questions(limit: pageSize, offset: offset)
            guard !questions.isEmpty else { throw QuestionVectorError.noIndexableQuestion }
            for question in questions {
                if let chunk = QuestionEmbeddingText.chunks(from: question).first {
                    return try await embedder.embed(chunk)
                }
            }
            offset += questions.count
        }
    }

    /// 证据词匹配用的全文文本；与测试里的 `RecallBank.searchableText` 保持一致。
    private static func searchableText(_ question: Question) -> String {
        [question.ask, question.explanation, question.knowledge,
         question.optionA, question.optionB, question.optionC, question.optionD]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    private func validate(_ preview: EmbeddingPreview) throws {
        guard preview.vector.count == QuestionVector.vectorDimensions else {
            throw QuestionVectorError.invalidDimension(
                expected: QuestionVector.vectorDimensions, actual: preview.vector.count)
        }
    }
}
