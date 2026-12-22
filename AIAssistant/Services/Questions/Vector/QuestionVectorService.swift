import Foundation

/// 题目向量的构建与检索入口。
/// 向量化复用 `ChineseEmbeddingService`，向量与元数据写入 ObjectBox 的 HNSW 索引。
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

    /// 增量补全索引：模型、模板或维度变化时清空重建，否则只处理题库里新增的题。
    func synchronize(pageSize: Int = 200,
                     progress: @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> SyncResult {
        let total = try database.questionCount()
        guard total > 0 else {
            print("[QuestionVector] sync skipped: 题库为空")
            return SyncResult(indexed: 0, skipped: 0, rebuilt: false)
        }

        let firstPreview = try await firstEmbedding(pageSize: pageSize)
        try validate(firstPreview)

        let existing = try store.firstEntry()
        let compatible = existing.map {
            $0.modelIdentifier == firstPreview.modelIdentifier
                && $0.revision == firstPreview.revision
                && $0.algorithm == QuestionEmbeddingText.algorithm
        } ?? false

        let rebuilt = !compatible
        var storedIDs = Set<Int64>()
        if rebuilt {
            try store.removeAll()
        } else {
            storedIDs = try store.storedQuestionIDs()
        }
        print("[QuestionVector] sync start: total=\(total), rebuild=\(rebuilt), stored=\(storedIDs.count)")

        var indexed = 0
        var skipped = 0
        var processed = 0
        var offset = 0
        var batch: [QuestionVector] = []

        while offset < total {
            try Task.checkCancellation()
            let questions = try database.questions(limit: pageSize, offset: offset)
            if questions.isEmpty { break }
            var pending: [(question: Question, chunk: String)] = []
            for question in questions {
                try Task.checkCancellation()
                processed += 1

                if storedIDs.contains(question.id) {
                    skipped += 1
                } else {
                    let chunks = QuestionEmbeddingText.chunks(from: question)
                    if chunks.isEmpty {
                        skipped += 1
                    } else {
                        // 一道题拆成多个片段；同一批一起编码，模型只加载一次。
                        for chunk in chunks {
                            pending.append((question: question, chunk: chunk))
                        }
                    }
                }
                await progress(processed, total)
            }

            if !pending.isEmpty {
                let previews = try await embedder.embedAll(pending.map { $0.chunk })
                for (preview, item) in zip(previews, pending) {
                    try validate(preview)
                    batch.append(QuestionVector(question: item.question, embedding: preview,
                                                algorithm: QuestionEmbeddingText.algorithm))
                    indexed += 1
                    if batch.count >= 64 {
                        try store.put(batch)
                        batch.removeAll(keepingCapacity: true)
                    }
                }
            }
            offset += questions.count
        }

        if !batch.isEmpty {
            try store.put(batch)
        }
        print("[QuestionVector] sync finished: vectors=\(indexed), skippedQuestions=\(skipped)")
        return SyncResult(indexed: indexed, skipped: skipped, rebuilt: rebuilt)
    }

    /// 准备嵌入模型资源，缺失时由系统下载；资源已就绪时不会重复请求。
    func prepareEmbedding() async throws {
        try await embedder.prepare()
    }

    /// 索引指纹：模板、模型、维度与题库内容任一变化都会得到不同结果。
    func indexSignature() async throws -> String {
        let model = try await embedder.signature()
        let fingerprint = try database.questionFingerprint()
        return [
            QuestionEmbeddingText.algorithm,
            model.modelIdentifier,
            String(model.revision),
            String(model.dimension),
            fingerprint,
        ].joined(separator: "|")
    }

    func indexedQuestionCount() async throws -> Int {
        try store.count()
    }

    /// 纯向量召回，距离越小越相关；低于相关度阈值的命中会被丢弃，重复题目只保留最靠前的一条。
    func search(_ query: String,
                subject: Question.Subject? = nil,
                section: Int? = nil,
                kind: Question.Kind? = nil,
                topK: Int = 8,
                maxDistance: Double = 0.3) async throws -> [Match] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // 领域口语归一：用户口语（右拐/刹车/鸣笛）映射为题库规范表述。
        // 只在查询侧做，题库文本与向量索引保持不变。
        let query = QueryNormalizer.normalize(trimmed)
        guard !query.isEmpty, topK > 0 else { return [] }
        if query != trimmed {
            print("[Recall] normalized: \(trimmed) -> \(query)")
        }
        print("[Recall] ----- begin: chars=\(query.count), topK=\(topK), "
            + "subject=\(subject.map { String($0.rawValue) } ?? "-"), "
            + "section=\(section.map(String.init) ?? "-"), "
            + "kind=\(kind.map { String($0.rawValue) } ?? "-") -----")

        let preview = try await embedder.embed(query)
        try validate(preview)

        guard let first = try store.firstEntry() else {
            print("[Recall] ----- end: index empty -----")
            return []
        }
        guard first.modelIdentifier == preview.modelIdentifier,
              first.revision == preview.revision,
              first.algorithm == QuestionEmbeddingText.algorithm else {
            throw QuestionVectorError.indexOutOfDate
        }

        // 一道题有多个片段向量；证据词重排前必须把足够多的候选取进来，
        // 否则排序靠后的正确题根本不在窗口里。经验值：正确题常落在第 60~100 名，
        // 乘以每题约 3 个片段，需要 300~500 个片段窗口。
        let hasFilters = subject != nil || section != nil || kind != nil
        let candidateCount = hasFilters ? topK * 128 : topK * 64
        let hits = try store.nearest(
            to: preview.vector.map(Float.init), limit: candidateCount,
            subjectID: subject?.rawValue, section: section, type: kind?.rawValue)
        print("[Recall] candidates=\(hits.count), requested=\(candidateCount)")

        // 一道题有多个片段向量；命中已按距离升序，同一题只保留最近的片段（按题聚合）。
        var seenQuestionIDs = Set<Int64>()
        let uniqueHits = hits.filter { seenQuestionIDs.insert($0.questionID).inserted }
        let questions = try database.questions(ids: uniqueHits.map(\.questionID))
        let byID = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, $0) })
        let matches = uniqueHits.compactMap { hit in
            byID[hit.questionID].map { Match(question: $0, distance: hit.distance) }
        }

        // 证据词重排：题干片段的通用词相似度高但语义可能相反，
        // 依据词常藏在解析/知识点里。按查询词命中给距离折扣后再排序；
        // 阈值过滤仍用原始距离，避免把不相关题拉进结果。
        let reranked = RecallRanking.rerank(
            matches, query: query,
            distance: { $0.distance },
            text: { Self.searchableText($0.question) })
        let ordered = reranked.map(\.element)
        for item in reranked.prefix(candidateCount) where item.evidenceBonus > 0 {
            print("[Recall] evidence id=\(item.element.question.id) "
                + "distance=\(String(format: "%.4f", item.distance)) "
                + "bonus=\(String(format: "%.4f", item.evidenceBonus)) "
                + "adjusted=\(String(format: "%.4f", item.adjustedDistance))")
        }

        // 距离过远的命中与题库无关；同一题干只保留最靠前的一条，避免省市级重复题占满上下文。
        let filtered = RecallFilter.apply(
            to: ordered,
            maxDistance: maxDistance,
            distance: { $0.distance },
            key: { match in
                match.question.ask?
                    .components(separatedBy: .whitespacesAndNewlines).joined() ?? ""
            })
        print("[Recall] filtered: distanceDropped=\(filtered.droppedByDistance), "
            + "duplicateDropped=\(filtered.droppedByDuplicate), maxDistance=\(maxDistance)")

        let limited = Array(filtered.elements.prefix(topK))
        for (rank, match) in limited.enumerated() {
            let ask = match.question.ask?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            print("[Recall] #\(rank + 1) distance=\(String(format: "%.4f", match.distance)) "
                + "id=\(match.question.id) \(String(ask.prefix(30)))")
        }
        print("[Recall] ----- end: hits=\(limited.count) -----")
        return limited
    }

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
