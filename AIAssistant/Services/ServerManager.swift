import Foundation

/// 只编排一次请求；路由、检索、提示词、生成和日志均由注入部件负责。
@available(iOS 27.0, macOS 27.0, *)
actor ServerManager {
    private let router: any ChatRouting
    private let retriever: any ChatRetrieving
    private let promptBuilder: any ChatPromptBuilding
    private let generator: any ChatGenerating
    private let telemetry: any ChatTelemetry

    init(
        router: any ChatRouting,
        retriever: any ChatRetrieving,
        promptBuilder: any ChatPromptBuilding,
        generator: any ChatGenerating,
        telemetry: any ChatTelemetry
    ) {
        self.router = router
        self.retriever = retriever
        self.promptBuilder = promptBuilder
        self.generator = generator
        self.telemetry = telemetry
    }

    /// 正文和引用分别输出，界面无需从模型文字中猜题目编号。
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

        let ordinaryRequest = promptBuilder.ordinaryRequest(for: request)
        let retrieval = await retriever.retrieve(for: request)
        let groundedPrompt: QuestionChatPrompt?
        if let retrieval {
            do {
                groundedPrompt = try promptBuilder.groundedPrompt(for: request, retrieval: retrieval)
            } catch {
                telemetry.log("[RAG] skip: 提示词构造失败 \(error)")
                groundedPrompt = nil
            }
        } else {
            groundedPrompt = nil
        }

        let query = request.messages.last?.content ?? ""
        let confidence = RouteConfidence.assess(retrieval, query: query)

        // 超纲时不能把题库资料塞进提示词：那些命中只是双塔模型的最近邻，不是答案。
        // 交给云端用通用知识回答，比带着 5 条无关题去答要好。
        let useGrounding = confidence != .outOfDomain
        let groundedRequest: StreamRequest? = useGrounding ? groundedPrompt?.request : nil
        let baseRequest = groundedRequest ?? ordinaryRequest
        let route = router.route(for: baseRequest, confidence: confidence)

        // 依据偏弱但仍在端侧作答时，明确告诉模型别硬套题库编号。
        var modelRequest = baseRequest
        if confidence == .borderline, route == .local {
            modelRequest = baseRequest.appendingSystemHint(
                "本次检索到的题库资料与问题的相关性可能较低。若无法据此回答，"
                + "请直接说明题库中未找到相关内容，不要编造引用编号。")
        }

        telemetry.log("[ServerManager] route = \(route), confidence = \(confidence)")
        telemetry.logPrompt(modelRequest)
        if let groundedPrompt, useGrounding {
            continuation.yield(.citations(groundedPrompt.citations))
        }

        let stream = await generator.stream(route: route, request: modelRequest)
        for try await delta in stream {
            try Task.checkCancellation()
            guard !delta.isEmpty else { continue }
            continuation.yield(.text(delta))
        }
        try Task.checkCancellation()
    }

}
