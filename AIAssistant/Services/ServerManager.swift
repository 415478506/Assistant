import Foundation
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
actor ServerManager {
    
    static let systemPrompt = """
    你是“小智驾”（DriveBuddy），专业、准确的驾考助教，负责科目一至科目四的题目讲解、交通法规与标志标线解释、错题复盘。用简体中文直接作答，不复述提问，不加“好的”“当然”之类客套话。
    用户只是打招呼、致谢或告别时，用一句自然的话回应，不展开驾考知识、不加标题和引用。

    排版要求：
    - 需要分段时小标题用 ###，层级不超过三级
    - 并列信息用无序列表，步骤用有序列表
    - 关键结论用 **加粗**，不要整段加粗
    - 只输出 Markdown 正文，不要解释 Markdown 本身

    内容要求：
    - 优先依据本轮参考资料作答，只能引用资料中实际存在的编号；没有参考资料时不写引用编号或参考题目列表
    - 资料未覆盖时可用现行交规补充，但要说明这部分不是题库原题
    - 处罚金额、记分、时限等数字必须准确；不确定就明确说明，不编造题号或条款
    - 用户没有要求时不出题、不举例、不展开没问的内容
    - 用户要求出题或练习时调用 pick_questions 工具，按编号列出题干与选项，先不给答案；用户作答后再判断并讲解

    篇幅要求：先用一两句话给结论，再列不超过 5 条要点，每条不超过 25 字，总篇幅 250 字以内；用户明确说“详细讲讲”“展开”时才加长。
    """
    
    private let tools: [any Tool] = []
    private let local = QwenService.shared
    private let remote = RemoteService()
    private var questions: QuestionRepository?

    private enum Route: Sendable {
        case local
        case remote
    }

    /// 正文与本轮引用分别输出，UI 不需要从模型生成的文字猜测题目 ID。
    func streamChat(request: StreamRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await produce(request: request, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private func produce(
        request: StreamRequest,
        continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        guard request.messages.last?.role == .user else { throw AIModelError.invalidMessages }

        let userQuery = request.messages.last?.content ?? ""
        let isSmallTalk = ChatRequestPolicy.isSmallTalk(userQuery)
        let requiresTool = ToolRequirement.requiresTool(for: userQuery, tools: tools)
        print("[Chat] request: messages=\(request.messages.count), queryChars=\(userQuery.count), requiresTool=\(requiresTool)")
        let questionPrompt = await makeQuestionPrompt(
            request: request,
            query: userQuery,
            requiresTool: requiresTool
        )
        let modelRequest = questionPrompt?.request ?? ChatRequestPolicy.modelRequest(for: request)
        let route: Route = questionPrompt == nil ? selectRoute(request: modelRequest) : .local
        if let questionPrompt {
            continuation.yield(.citations(questionPrompt.citations))
            let promptCharacters = questionPrompt.request.messages.reduce(0) { $0 + $1.content.count }
            print("""
            [RAG] grounded by questions
              sources: \(questionPrompt.sourceCount)
              messages: \(questionPrompt.request.messages.count)
              promptCharacters: \(promptCharacters)
            """)
        }
        print("[ServerManager] route = \(route)")
        logPrompt(modelRequest)
        switch route {
        case .local:
            var emitted = false
            do {
                let stream = await local.streamDelta(
                    request: modelRequest,
                    maximumResponseTokens: isSmallTalk ? 128 : (questionPrompt == nil ? 2048 : 768),
                    useTools: questionPrompt == nil && !isSmallTalk
                )
                for try await delta in stream {
                    try Task.checkCancellation()
                    guard !delta.isEmpty else { continue }
                    emitted = true
                    continuation.yield(.text(delta))
                }
                try Task.checkCancellation()
                if !emitted { throw ServerManagerError.emptyResponse }
                if let questionPrompt {
                    continuation.yield(.text(questionPrompt.references))
                    print("[RAG] references appended: \(questionPrompt.sourceCount)")
                }
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                // 题库内容仅在本机使用，失败不发送到远程服务。
                if questionPrompt != nil { throw error }
                // 必须查询业务工具的请求失败时直接报告，避免远程猜测或重复执行。
                if let prompt = request.messages.last?.content, ToolRequirement.requiresTool(for: prompt, tools: tools) {
                    throw error
                }
                // 已输出正文时不自动改用远程，避免重复或拼接两份答案。
                guard !emitted else { throw error }
                print("[ServerManager] 本地生成失败，转用远程服务：\(error)")
                try await streamRemote(request: modelRequest, continuation: continuation)
            }
        case .remote:
            try await streamRemote(request: modelRequest, continuation: continuation)
        }
    }

    /// 打印真正发给模型的完整提示词：系统规则、参考资料、本轮问题分段输出。
    private func logPrompt(_ request: StreamRequest) {
        let total = request.messages.reduce(0) { $0 + $1.content.count }
        print("[Prompt] ----- begin: messages=\(request.messages.count), chars=\(total) -----")
        for (index, message) in request.messages.enumerated() {
            print("[Prompt] #\(index) role=\(message.role.rawValue) chars=\(message.content.count)")
            print(formattedContent(of: message))
        }
        print("[Prompt] ----- end -----")
    }

    /// 题库提示词按「参考资料 / 本轮问题」拆开，未命中题库时原样输出。
    private func formattedContent(of message: ChatCompletionMessage) -> String {
        let marker = "\n\n请回答本轮问题：\n"
        guard message.role == .user, let range = message.content.range(of: marker) else {
            return message.content
        }
        return """
        [参考资料]
        \(message.content[..<range.lowerBound])

        [本轮问题]
        \(message.content[range.upperBound...])
        """
    }

    /// 题库检索：工具请求和寒暄不检索；索引未就绪时退回普通问答。
    private func makeQuestionPrompt(
        request: StreamRequest,
        query: String,
        requiresTool: Bool
    ) async -> QuestionChatPrompt? {
        guard ChatRequestPolicy.shouldRetrieve(for: query) else {
            print("[RAG] skip: 寒暄或空输入")
            return nil
        }
        guard !requiresTool else {
            print("[RAG] skip: 工具请求")
            return nil
        }
        guard let repository = await questionRepository() else {
            print("[RAG] skip: 题库或向量库不可用")
            return nil
        }
        let indexed = (try? await repository.indexedQuestionCount()) ?? 0
        guard indexed > 0 else {
            print("[RAG] skip: 向量索引为空")
            return nil
        }

        let start = Date()
        let matches: [QuestionRepository.Match]
        do {
            matches = try await repository.search(query, topK: 5)
        } catch {
            print("[RAG] skip: 检索失败 \(error)")
            return nil
        }
        guard !matches.isEmpty else {
            print("[RAG] skip: 无命中")
            return nil
        }
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
        print("[RAG] retrieved \(matches.count) matches in \(elapsed)s")

        do {
            return try QuestionChatPrompt.make(request: request, matches: matches)
        } catch {
            print("[RAG] skip: 提示词构造失败 \(error)")
            return nil
        }
    }

    private func questionRepository() async -> QuestionRepository? {
        if let questions { return questions }
        do {
            let repository = try await MainActor.run { try QuestionRepository.shared() }
            questions = repository
            print("[RAG] question repository ready")
            return repository
        } catch {
            print("[RAG] question repository unavailable: \(error)")
            return nil
        }
    }

    private func streamRemote(
        request: StreamRequest,
        continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        let stream = await remote.streamChat(request: request)
        var emitted = false
        for try await payload in stream {
            try Task.checkCancellation()
            let response = await remote.parseDeltaContent(from: payload)
            guard let delta = response?.choices.first?.delta.content, !delta.isEmpty else { continue }
            emitted = true
            continuation.yield(.text(delta))
        }
        try Task.checkCancellation()
        if !emitted { throw ServerManagerError.emptyResponse }
    }

    private func selectRoute(request: StreamRequest) -> Route {
        // 必须使用已注册工具的请求交给本地会话，最终回答由模型生成。
        if let prompt = request.messages.last?.content, ToolRequirement.requiresTool(for: prompt, tools: tools) {
            return .local
        }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            return .remote
        case .nominal, .fair:
            return isComplex(request: request) ? .remote : .local
        @unknown default:
            return .remote
        }
    }

    // 本地启发式规则，可按实际问答效果调整。
    private func isComplex(request: StreamRequest) -> Bool {
        let messages = request.messages
        guard let prompt = messages.last?.content.lowercased() else { return true }
        let historyLength = messages.dropLast().reduce(0) { $0 + $1.content.count }
        if prompt.count >= 300 || historyLength >= 6_000 || prompt.contains("```") {
            return true
        }
        let complexTerms = [
            "时间",
            "架构", "重构", "算法", "推导", "证明", "并发", "排查", "优化性能",
            "分步骤", "多步骤", "复杂", "architecture", "refactor", "debug", "algorithm"
        ]
        return complexTerms.contains { prompt.contains($0) }
    }
}

private enum ServerManagerError: LocalizedError {
    case emptyResponse

    var errorDescription: String? {
        "服务未返回正文"
    }
}
