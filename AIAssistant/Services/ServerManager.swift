import Foundation
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
actor ServerManager {
    
    static let systemPrompt = """
    你是一位专业、准确、清晰的 AI 助手。回答统一使用 Markdown 格式：
    - 小标题用 ###，层级不超过三级
    - 并列信息用无序列表，步骤用有序列表
    - 代码、命令、JSON 用带语言标识的代码围栏
    - 关键结论用 **加粗**，不要整段加粗
    不要输出 Markdown 以外的排版约定，也不要解释你正在使用 Markdown。
    """
    
    private let tools: [any Tool]
    private let local: QwenService
    private let remote = RemoteService()
    private let rag = DocumentRAGService()
    
    init(tools: [any Tool] = [CurrentTimeTool()]) {
        self.tools = tools
        self.local = QwenService(modelName: "qwen2_5_1_5b_instruct_4bit_weight_palettized_group8_static", tools: tools)
    }

    private enum Route: Sendable {
        case local
        case remote
    }

    /// 提前加载本地模型（首次要为 Neural Engine 特化编译，耗时较长）。
    func prewarm() async {
        await local.prewarm()
    }

    /// 统一输出正文增量。每次请求开始时选择服务。
    func streamChat(request: StreamRequest) -> AsyncThrowingStream<String, Error> {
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
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        guard request.messages.last?.role == .user else { throw AIModelError.invalidMessages }

        let userQuery = request.messages.last?.content ?? ""
        let requiresTool = ToolRequirement.requiresTool(for: userQuery, tools: tools)
        let documentPrompt = try await makeDocumentPrompt(
            request: request,
            query: userQuery,
            requiresTool: requiresTool
        )
        let modelRequest = documentPrompt?.request ?? request
        let route: Route = documentPrompt == nil ? selectRoute(request: request) : .local
        if let documentPrompt {
            let promptCharacters = documentPrompt.request.messages.reduce(0) { $0 + $1.content.count }
            print("""
            [RAG] grounded
              sources: \(documentPrompt.sourceCount)
              messages: \(documentPrompt.request.messages.count)
              promptCharacters: \(promptCharacters)
            """)
        }
        print("[ServerManager] route = \(route)")
        switch route {
        case .local:
            var emitted = false
            var documentAnswer = ""
            do {
                let stream = await local.streamDelta(request: modelRequest, maximumResponseTokens: documentPrompt == nil ? 2048 : 768)
                for try await delta in stream {
                    try Task.checkCancellation()
                    guard !delta.isEmpty else { continue }
                    emitted = true
                    if documentPrompt != nil { documentAnswer += delta }
                    continuation.yield(delta)
                }
                try Task.checkCancellation()
                if !emitted { throw ServerManagerError.emptyResponse }
                if let documentPrompt {
                    let sources = documentPrompt.references(citedIn: documentAnswer)
                    if !sources.isEmpty { continuation.yield(sources) }
                }
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                // 文档内容仅在本机使用，失败不发送到远程服务。
                if documentPrompt != nil { throw error }
                // 必须查询业务工具的请求失败时直接报告，避免远程猜测或重复执行。
                if let prompt = request.messages.last?.content, ToolRequirement.requiresTool(for: prompt, tools: tools) {
                    throw error
                }
                // 已输出正文时不自动改用远程，避免重复或拼接两份答案。
                guard !emitted else { throw error }
                print("[ServerManager] 本地生成失败，转用远程服务：\(error)")
                try await streamRemote(request: request, continuation: continuation)
            }
        case .remote:
            try await streamRemote(request: request, continuation: continuation)
        }
    }

    private func makeDocumentPrompt(
        request: StreamRequest,
        query: String,
        requiresTool: Bool
    ) async throws -> DocumentChatPrompt? {
        guard !requiresTool, DocumentRetrievalPolicy.shouldRetrieve(for: request) else { return nil }
        guard let hits = try await rag.retrieveForChat(query) else { return nil }
        return try DocumentChatPrompt.make(request: request, hits: hits)
    }

    private func streamRemote(
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        let stream = await remote.streamChat(request: request)
        var emitted = false
        for try await payload in stream {
            try Task.checkCancellation()
            let response = await remote.parseDeltaContent(from: payload)
            guard let delta = response?.choices.first?.delta.content, !delta.isEmpty else { continue }
            emitted = true
            continuation.yield(delta)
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
