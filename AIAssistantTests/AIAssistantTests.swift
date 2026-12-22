//
//  AIAssistantTests.swift
//  AIAssistantTests
//

import Foundation
import Testing
@testable import AIAssistant

@Suite("题目召回")
struct AIAssistantTests {
    /// 与 `QuestionVectorService.search` 的默认值保持一致。
    private static let productionMaxDistance = 0.3
    /// 仅用于诊断：历史评测基准使用的宽松阈值。
    private static let diagnosticMaxDistance = 0.45
    /// 与 `QuestionVectorService.search` / `QuestionRepository` 的默认 topK 对齐。
    private static let topK = 8
    /// 与生产的 HNSW 候选窗口一致（无过滤条件时 topK * 64 个片段命中）。
    private static let candidateCount = topK * 64

    // MARK: - 规则测试（不需要嵌入模型）

    @Test("距离阈值过滤超阈值候选")
    func distanceThreshold() {
        let items = [0.12, 0.30, 0.31, 0.60].enumerated().map { Item(id: $0.offset, distance: $0.element) }
        let outcome = RecallFilter.apply(to: items, maxDistance: 0.3, distance: \.distance, key: { _ in nil })
        #expect(outcome.elements.map(\.id) == [0, 1])
        #expect(outcome.droppedByDistance == 2)
        #expect(outcome.droppedByDuplicate == 0)
    }

    @Test("领域口语归一为题库术语")
    func normalizeColloquialQuery() {
        #expect(QueryNormalizer.normalize("我想右拐") == "我想右转")
        #expect(QueryNormalizer.normalize("一脚急刹车") == "一脚急制动")
        #expect(QueryNormalizer.normalize("踩刹车") == "制动")
        #expect(QueryNormalizer.normalize("鸣笛让他让开") == "鸣喇叭让他让开")
        #expect(QueryNormalizer.normalize("打开双闪") == "打开危险报警闪光灯")
        #expect(QueryNormalizer.normalize("频繁变道") == "频繁变更车道")
        #expect(QueryNormalizer.normalize("路口调头") == "路口掉头")
        // 标准表述不应被二次改写
        #expect(QueryNormalizer.normalize("路口右转") == "路口右转")
        #expect(QueryNormalizer.normalize("变更车道") == "变更车道")
        #expect(QueryNormalizer.normalize("掉头") == "掉头")
        #expect(QueryNormalizer.normalize("危险报警闪光灯") == "危险报警闪光灯")
    }

    @Test("同题干去重保留距离最近的一条")
    func deduplicateKeepsNearest() {
        let items = [
            Item(id: 1, distance: 0.10, ask: "雾天开什么灯"),
            Item(id: 2, distance: 0.20, ask: "雾天 开什么灯"),
            Item(id: 3, distance: 0.30, ask: "雨天怎么办"),
        ]
        let outcome = RecallFilter.apply(to: items, maxDistance: 0.3, distance: \.distance, key: \.ask)
        #expect(outcome.elements.map(\.id) == [1, 3])
        #expect(outcome.droppedByDuplicate == 1)
    }

    // MARK: - 真实题库评测

    /// 默认跳过；在 Xcode 方案的测试环境变量中设置 `RECALL_EVAL=1` 后运行。
    /// 评测不依赖 ObjectBox 索引，直接在题库上做暴力余弦检索，便于定位召回失败原因。
    @Test("标注题在生产阈值下的 Top-8 召回", .enabled(if: RecallEvaluator.enabled))
    func labeledRecall() async throws {
        let database = try QuestionDatabase(url: try Self.databaseURL())
        let total = try database.questionCount()
        guard total > 0 else {
            Issue.record("题库为空，无法运行召回评测")
            return
        }

        let questions = try database.questions(limit: total)
        let embedder = ChineseEmbeddingService()
        do {
            // 与 App 的 QuestionIndexCoordinator 一致：先确保中文模型资源就绪。
            try await embedder.prepare()
        } catch {
            Issue.record(Comment(rawValue: "中文嵌入模型资源不可用：\(error.localizedDescription)。"
                + "请联网后在 App 中完成一次模型下载，再运行本评测。"))
            return
        }
        let signature = try await embedder.signature()

        var owners: [Question] = []
        var texts: [String] = []
        for question in questions {
            for chunk in QuestionEmbeddingText.chunks(from: question) {
                owners.append(question)
                texts.append(chunk)
            }
        }
        guard !owners.isEmpty else {
            Issue.record("题库中没有可向量化的题目片段")
            return
        }

        let cacheKey = "\(QuestionEmbeddingText.algorithm)|\(signature.modelIdentifier)|"
            + "\(signature.revision)|\(signature.dimension)|\(try database.questionFingerprint())"
        let ids = owners.map(\.id)
        let vectors: [[Double]]
        if let cached = VectorCache.read(key: cacheKey, ids: ids) {
            vectors = cached
        } else {
            vectors = try await embedder.embedAll(texts).map(\.vector)
            VectorCache.write(key: cacheKey, ids: ids, vectors: vectors)
        }

        let entries = zip(owners, vectors).map { IndexedVector(question: $0.0, vector: $0.1) }
        let bank = RecallBank(entries: entries, candidateCount: Self.candidateCount)
        // 与生产 search 入口一致：查询先做领域口语归一，再用归一化文本编码与提取证据词。
        let normalizedQueries = RecallEvaluator.cases.map { QueryNormalizer.normalize($0.query) }
        let queryVectors = try await embedder.embedAll(normalizedQueries).map(\.vector)

        var failures: [String] = []
        var referenceHits = 0
        var keywordOnlyCases: [Int] = []
        for (offset, item) in RecallEvaluator.cases.enumerated() {
            let hits = bank.search(query: queryVectors[offset],
                                   queryText: normalizedQueries[offset],
                                   topK: Self.topK,
                                   maxDistance: Self.productionMaxDistance)
            var hitIDs = hits.map(\.id)
            var idHit = !Set(hitIDs).isDisjoint(with: Set(item.expected))
            let combinedText = hits.map(\.text).joined(separator: " ")
            var evidenceHit = !item.signals.isEmpty && item.signals.allSatisfy(combinedText.contains)

            if idHit { referenceHits += 1 }
            else if evidenceHit { keywordOnlyCases.append(item.id) }

            print("[RecallEval] #\(item.id) query=\(normalizedQueries[offset]) "
                + "hit=\(idHit || evidenceHit) idHit=\(idHit) "
                + "evidence=\(evidenceHit) ids=\(hitIDs) "
                + "asks=\(hits.map { $0.ask?.prefix(18) ?? "" })")

            guard idHit || evidenceHit else {
                failures.append("#\(item.id) \(item.note)：期望 \(item.expected)，实际 \(hitIDs)")
                let candidates = bank.rankedCandidates(query: queryVectors[offset])
                for line in bank.diagnostics(query: queryVectors[offset],
                                             queryText: normalizedQueries[offset],
                                             expectedIDs: item.expected,
                                             candidates: candidates,
                                             topK: Self.topK,
                                             maxDistance: Self.productionMaxDistance,
                                             candidateCount: bank.candidateCount) {
                    print("[RecallDetail] #\(item.id) \(line)")
                }
                continue
            }

            // 生产阈值下命中、但宽松阈值才能召回的题，单独标记为“阈值敏感”。
            let relaxed = bank.search(query: queryVectors[offset],
                                      queryText: item.query,
                                      topK: Self.topK,
                                      maxDistance: Self.diagnosticMaxDistance)
            if !Set(relaxed.map(\.id)).isDisjoint(with: Set(item.expected)), !idHit {
                print("[RecallDetail] #\(item.id) thresholdSensitive "
                    + "(0.3 未命中参考题，0.45 命中)")
            }
        }

        print("[RecallEval] referenceHit@\(Self.topK)=\(referenceHits)/\(RecallEvaluator.cases.count), "
            + "keywordOnlyCases=\(keywordOnlyCases), failures=\(failures.count)")
        #expect(failures.isEmpty, Comment(rawValue: "召回失败 \(failures.count)/\(RecallEvaluator.cases.count)：\n"
            + failures.joined(separator: "\n")))
    }

    private static func databaseURL() throws -> URL {
        let candidates = [
            Bundle.main.url(forResource: "prepare_db", withExtension: "db"),
            Bundle.main.url(forResource: "prepare_db", withExtension: "db", subdirectory: "Db"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("AIAssistant/Db/prepare_db.db"),
        ]
        guard let url = candidates.compactMap({ $0 }).first(where: {
            FileManager.default.fileExists(atPath: $0.path)
        }) else {
            throw TestError.missingDatabase
        }
        return url
    }
}

// MARK: - 测试数据

private enum TestError: LocalizedError {
    case missingDatabase

    var errorDescription: String? {
        switch self {
        case .missingDatabase: "未找到 AIAssistant/Db/prepare_db.db"
        }
    }
}

private enum RecallEvaluator {
    static let enabled = true

    struct Case {
        let id: Int
        let query: String
        let expected: [Int64]
        /// 参考题不唯一时，Top-5 文本出现这些词也算命中证据。
        let signals: [String]
        let note: String
    }

    static let cases: [Case] = [
        Case(id: 1, query: "路口右转，前面同车道的车还在等放行信号，我应该怎么办？",
             expected: [1176], signals: ["依次"], note: "依次停车等候"),
        Case(id: 2, query: "我想右拐，但前车还没走，能从旁边挤过去或者鸣笛让他让开吗？",
             expected: [1176], signals: ["依次"], note: "不能，应依次等候"),
        Case(id: 3, query: "超完车以后，可以马上打右转向灯回到原车道吗？",
             expected: [1266], signals: ["安全距离"], note: "先拉开安全距离再驶回"),
        Case(id: 4, query: "刚超过前车就往右并回去，省掉拉开距离这一步行不行？",
             expected: [1266], signals: ["安全距离"], note: "不行，需确认安全距离"),
        Case(id: 5, query: "我是按绿灯正常走的，遇到行人横穿，还需要让行吗？",
             expected: [25623], signals: ["让行"], note: "仍需让行"),
        Case(id: 6, query: "雾天开车应该开启哪些灯光？",
             expected: [1482, 2486], signals: ["雾灯", "危险报警"], note: "雾灯、危险报警闪光灯"),
        Case(id: 7, query: "雨天路很滑，一脚急刹车容易出什么问题？",
             expected: [1473, 2477], signals: ["侧滑"], note: "容易侧滑或横滑"),
        Case(id: 8, query: "在雨天湿滑路面，应尽量避免紧急制动吗？",
             expected: [1473, 2477], signals: ["侧滑"], note: "是"),
        Case(id: 9, query: "在隧道里面超车、会车时使用远光灯，这两种操作正确吗？",
             expected: [15760], signals: ["远光灯"], note: "两种都不正确"),
        Case(id: 10, query: "在洞里开车，会车时开远光灯安全吗？",
             expected: [15760], signals: ["远光灯"], note: "不安全"),
        Case(id: 11, query: "为了预防爆胎，先把轮胎气压放低一点，这样好吗？",
             expected: [2444, 15828], signals: ["胎压"], note: "胎压过低也有爆胎风险"),
        Case(id: 12, query: "为了避免爆胎，平时应该做哪些检查和维护？",
             expected: [15828], signals: ["轮胎"], note: "检查轮胎、清理异物"),
        Case(id: 13, query: "“更换有裂纹或损伤的轮胎”，是让我换上一个有裂纹的轮胎吗？",
             expected: [2444, 15828], signals: ["轮胎"], note: "换下损伤轮胎"),
        Case(id: 14, query: "路边临时停车，只挡住行人一小会儿也没关系吧？",
             expected: [1280], signals: ["妨碍"], note: "不得妨碍通行"),
        Case(id: 15, query: "频繁左右变道赶路，不算驾驶陋习吧？",
             expected: [1470], signals: ["陋习"], note: "属于驾驶陋习"),
        Case(id: 16, query: "饮酒后驾驶机动车，一次记几分？",
             expected: [1210], signals: ["12分"], note: "题库记载 12 分"),
        Case(id: 17, query: "不按交通信号灯指示通行，一次记几分？",
             expected: [1329], signals: ["6分"], note: "题库记载 6 分"),
        Case(id: 18, query: "第一次取得汽车类准驾车型，实习期多久？",
             expected: [330668], signals: ["12个月"], note: "12 个月"),
        Case(id: 19, query: "初次取得摩托车类驾驶资格，实习期几个月？",
             expected: [188565], signals: ["12个月"], note: "12 个月"),
        Case(id: 20, query: "在浙江省，摩托车排量足够大就允许上高速吗？",
             expected: [329724, 329720], signals: ["摩托车", "高速"], note: "浙江省禁止摩托车上高速"),
    ]
}

// MARK: - 检索与诊断

private struct Item {
    let id: Int
    let distance: Double
    var ask: String? = nil
}

private struct Candidate {
    let distance: Double
    let question: Question
}

private struct IndexedVector {
    let question: Question
    let vector: [Double]
}

private struct Hit {
    let id: Int64
    let ask: String?
    let distance: Double
    let text: String
}

private struct RecallBank {
    let entries: [IndexedVector]
    let candidateCount: Int

    func search(query: [Double], queryText: String, topK: Int, maxDistance: Double) -> [Hit] {
        // 与生产一致：同一题的多个片段只保留最近的一个（按题聚合）。
        var seenQuestionIDs = Set<Int64>()
        let candidates = rankedCandidates(query: query).prefix(candidateCount).filter {
            seenQuestionIDs.insert($0.question.id).inserted
        }
        // 与生产一致：证据词命中给距离折扣后重排，阈值过滤仍用原始距离。
        let reranked = RecallRanking.rerank(
            candidates, query: queryText,
            distance: { $0.distance },
            text: { Self.searchableText($0.question) })
        let filtered = RecallFilter.apply(
            to: reranked.map(\.element),
            maxDistance: maxDistance,
            distance: { $0.distance },
            key: { $0.question.ask?.components(separatedBy: .whitespacesAndNewlines).joined() ?? "" })
        return filtered.elements.prefix(topK).map {
            Hit(id: $0.question.id, ask: $0.question.ask, distance: $0.distance, text: Self.searchableText($0.question))
        }
    }

    func rankedCandidates(query: [Double]) -> [Candidate] {
        let candidates = entries.map {
            Candidate(distance: 1 - dot(query, $0.vector), question: $0.question)
        }
        return candidates.sorted { $0.distance < $1.distance }
    }

    func diagnostics(query: [Double], queryText: String, expectedIDs: [Int64],
                     candidates: [Candidate], topK: Int, maxDistance: Double,
                     candidateCount: Int) -> [String] {
        var seenQuestionIDs = Set<Int64>()
        let windowed = candidates.prefix(candidateCount).filter {
            seenQuestionIDs.insert($0.question.id).inserted
        }
        let reranked = RecallRanking.rerank(
            windowed, query: queryText,
            distance: { $0.distance },
            text: { Self.searchableText($0.question) })
        let filtered = RecallFilter.apply(
            to: reranked.map(\.element),
            maxDistance: maxDistance,
            distance: { $0.distance },
            key: { $0.question.ask?.components(separatedBy: .whitespacesAndNewlines).joined() ?? "" })
        var lines = ["queryDimension=\(query.count), maxDistance=\(maxDistance), "
            + "distanceDropped=\(filtered.droppedByDistance), duplicateDropped=\(filtered.droppedByDuplicate)"]
        for id in expectedIDs {
            guard let rawIndex = candidates.firstIndex(where: { $0.question.id == id }) else {
                lines.append("expectedID=\(id), status=not_indexed")
                continue
            }
            guard let rerankedItem = reranked.first(where: { $0.element.question.id == id }) else {
                lines.append("expectedID=\(id), rawRank=\(rawIndex + 1), status=outside_candidate_window")
                continue
            }
            let filteredIndex = filtered.elements.firstIndex { $0.question.id == id }
            let status: String
            if rerankedItem.distance > maxDistance { status = "distance_filtered" }
            else if let filteredIndex { status = filteredIndex < topK ? "retained" : "below_topK" }
            else { status = "deduplicated" }
            let rerankIndex = reranked.firstIndex { $0.element.question.id == id }
            lines.append("expectedID=\(id), rawRank=\(rawIndex + 1), "
                + "rerankRank=\(rerankIndex.map { String($0 + 1) } ?? "-"), "
                + "distance=\(String(format: "%.6f", rerankedItem.distance)), "
                + "bonus=\(String(format: "%.4f", rerankedItem.evidenceBonus)), "
                + "filteredRank=\(filteredIndex.map { String($0 + 1) } ?? "-"), status=\(status)")
        }
        for (rank, item) in reranked.prefix(5).enumerated() {
            lines.append("rerankTop\(rank + 1) id=\(item.element.question.id), "
                + "distance=\(String(format: "%.6f", item.distance)), "
                + "bonus=\(String(format: "%.4f", item.evidenceBonus)), "
                + "ask=\((item.element.question.ask ?? "").prefix(50))")
        }
        return lines
    }

    private static func searchableText(_ question: Question) -> String {
        [question.ask, question.explanation, question.knowledge,
         question.optionA, question.optionB, question.optionC, question.optionD]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    private func dot(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count == rhs.count else { return 0 }
        return zip(lhs, rhs).map(*).reduce(0, +)
    }
}

// MARK: - 向量缓存

private enum VectorCache {
    private struct Payload: Codable {
        let key: String
        let ids: [Int64]
        let vectors: [Double]
    }

    static func read(key: String, ids: [Int64]) -> [[Double]]? {
        guard let url = fileURL(key: key), FileManager.default.fileExists(atPath: url.path),
              let payload = try? PropertyListDecoder().decode(Payload.self, from: Data(contentsOf: url)),
              payload.key == key, payload.ids == ids else { return nil }
        let dimension = payload.vectors.count / max(ids.count, 1)
        guard dimension > 0, dimension * ids.count == payload.vectors.count else { return nil }
        return stride(from: 0, to: payload.vectors.count, by: dimension).map {
            Array(payload.vectors[$0..<($0 + dimension)])
        }
    }

    static func write(key: String, ids: [Int64], vectors: [[Double]]) {
        guard let url = fileURL(key: key), let dimension = vectors.first?.count else { return }
        let payload = Payload(key: key, ids: ids, vectors: vectors.flatMap { $0 })
        try? PropertyListEncoder().encode(payload).write(to: url, options: .atomic)
        print("[RecallEval] cached \(ids.count) vectors, dimension=\(dimension)")
    }

    private static func fileURL(key: String) -> URL? {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aiassistant-recall-\(abs(key.hashValue)).plist")
    }
}
