import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct QuestionRetrieval: Sendable {
    let query: String
    let matches: [QuestionRepository.Match]
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatRetrieving: Sendable {
    func retrieve(for request: StreamRequest) async -> QuestionRetrieval?
}

/// 只负责判断是否检索、改写追问和召回题目；不拼装给模型的提示词。
@available(iOS 27.0, macOS 27.0, *)
actor QuestionRetriever: ChatRetrieving {
    private let isPrewarmed: @Sendable () async -> Bool
    private let repositoryFactory: @Sendable () async throws -> QuestionRepository
    private let telemetry: any ChatTelemetry
    private var questions: QuestionRepository?

    init(
        isPrewarmed: @escaping @Sendable () async -> Bool,
        repositoryFactory: @escaping @Sendable () async throws -> QuestionRepository,
        telemetry: any ChatTelemetry
    ) {
        self.isPrewarmed = isPrewarmed
        self.repositoryFactory = repositoryFactory
        self.telemetry = telemetry
    }

    func retrieve(for request: StreamRequest) async -> QuestionRetrieval? {
        let query = request.messages.last?.content ?? ""
        guard ChatRequestPolicy.shouldRetrieve(for: query) else {
            telemetry.log("[RAG] skip: 寒暄/复述/空输入")
            return nil
        }

        // 保留现有门槛：模型未预热时不检索题库。
        guard await isPrewarmed() else { return nil }
        guard let repository = await repository() else {
            telemetry.log("[RAG] skip: 题库或向量库不可用")
            return nil
        }
        let indexed = (try? await repository.indexedQuestionCount()) ?? 0
        guard indexed > 0 else {
            telemetry.log("[RAG] skip: 向量索引为空")
            return nil
        }

        let historyQueries = request.messages.dropLast()
            .filter { $0.role == .user }
            .map(\.content)
        guard !QueryComposer.hasUnresolvedReference(history: historyQueries, current: query) else {
            telemetry.log("[RAG] skip: 追问缺少上文锚点，交给带历史的普通问答")
            return nil
        }

        // 补全追问的主题；原始聊天记录不修改。
        let retrievalQuery = QueryComposer.compose(history: historyQueries, current: query)
        if retrievalQuery != query {
            telemetry.log("[Recall] composed: \(query) -> \(retrievalQuery)")
        }

        let start = Date()
        let matches: [QuestionRepository.Match]
        do {
            matches = try await repository.search(
                retrievalQuery,
                topK: RAGConfiguration.topK,
                maxDistance: RAGConfiguration.maxDistance
            )
        } catch {
            telemetry.log("[RAG] skip: 检索失败 \(error)")
            return nil
        }
        guard !matches.isEmpty else {
            telemetry.log("[RAG] skip: 无命中")
            return nil
        }

        #if DEBUG
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
        let brief = matches.map { "\($0.question.id)@\(String(format: "%.4f", $0.distance))" }
            .joined(separator: ", ")
        telemetry.log("[RAG] retrieved \(matches.count) matches in \(elapsed)s: \(brief)")
        #endif
        return QuestionRetrieval(query: retrievalQuery, matches: matches)
    }

    private func repository() async -> QuestionRepository? {
        if let questions { return questions }
        do {
            let repository = try await repositoryFactory()
            questions = repository
            telemetry.log("[RAG] question repository ready")
            return repository
        } catch {
            telemetry.log("[RAG] question repository unavailable: \(error)")
            return nil
        }
    }
}
