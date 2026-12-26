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
    private let telemetry = ChatTelemetry.shared
    private var questions: QuestionRepository?

    init(
        isPrewarmed: @escaping @Sendable () async -> Bool,
        repositoryFactory: @escaping @Sendable () async throws -> QuestionRepository
    ) {
        self.isPrewarmed = isPrewarmed
        self.repositoryFactory = repositoryFactory
    }

    func retrieve(for request: StreamRequest) async -> QuestionRetrieval? {
        let query = request.messages.last?.content ?? ""
        telemetry.log("[RAG][Retrieve] begin query=\(String(reflecting: query))")
        guard ChatRequestPolicy.shouldRetrieve(for: query) else {
            telemetry.log("[RAG][Retrieve] skip: policy rejected")
            return nil
        }

        // 改后：只记一句，照常检索。真正的等待发生在生成阶段，
        // loadCoreAIModel 会 await 同一个加载任务，不会重复加载。
        if await isPrewarmed() == false {
            telemetry.log("[RAG][Retrieve] model not prewarmed: retrieve anyway, generation will wait")
        }
        
        guard let repository = await repository() else {
            telemetry.log("[RAG][Retrieve] skip: question/vector repository unavailable")
            return nil
        }
        let indexed: Int
        do {
            indexed = try await repository.indexedQuestionCount()
        } catch {
            telemetry.log("[RAG][Retrieve] skip: index count failed \(error)")
            return nil
        }
        guard indexed > 0 else {
            telemetry.log("[RAG][Retrieve] skip: vector index empty")
            return nil
        }

        let historyQueries = request.messages.dropLast()
            .filter { $0.role == .user }
            .map(\.content)
 
        guard !QueryComposer.hasUnresolvedReference(history: historyQueries, current: query) else {
            telemetry.log("[RAG][Retrieve] skip: unresolved reference, use ordinary request with history")
            return nil
        }

        // 补全追问的主题；原始聊天记录不修改。
        let sections = (try? repository.sections()) ?? []
        let retrievalQuery = QueryComposer.compose(history: historyQueries, current: query, sections: sections)
        // 复算地区：search 内部用的是同一个纯函数、同一份 sections，结果必然一致。
        let resolvedSection = SectionMatcher.resolve(retrievalQuery, sections: sections)
        
        let start = Date()
        let matches: [QuestionRepository.Match]
        do {
            matches = try await repository.search(
                retrievalQuery,
                resolvedSection: resolvedSection,
                topK: RAGConfiguration.topK,
                maxDistance: RAGConfiguration.maxDistance
            )
        } catch {
            telemetry.log("[RAG][Retrieve] skip: search failed \(error)")
            return nil
        }
        
        guard !matches.isEmpty else {
            telemetry.log("[RAG] skip: 本地区无命中 section=\(resolvedSection.map(String.init) ?? "nil")")
            return nil
        }

        #if DEBUG
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
        let brief = matches.map { "\($0.question.id)@\(String(format: "%.4f", $0.distance))" }
            .joined(separator: ", ")
        telemetry.log("[RAG][Retrieve] matches=\(matches.count), elapsed=\(elapsed)s, id@distance=\(brief)")
        #endif
        
        return QuestionRetrieval(query: retrievalQuery, matches: matches)
    }

    // MARK: - 基础设施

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
