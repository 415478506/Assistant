import Foundation
import FoundationModels

/// 只编排一次请求；路由、检索、提示词、生成和日志均由注入部件负责。
@available(iOS 27.0, macOS 27.0, *)
actor ServerManager {
    private let router: any ChatRouting
    private let retriever: any ChatRetrieving
    private let promptBuilder: any ChatPromptBuilding
    private let generator: any ChatGenerating
    private let telemetry = ChatTelemetry.shared

    /// 题库没有对应原题时的统一说法。端侧不许凭常识编答案：
    /// 编出来的内容没有可溯源的条目，演示时经不起追问。
    private static let outOfDomainNotice =
        "题库里没有和这个问题对应的原题，我不替它编一个答案。可以换个问法，或者直接报题号，我把原题和解析调出来。"

    /// 工具轮失败（参数没抽出来 / 工具名不认识 / 执行抛错）时唯一的一句话。
    private static let toolFailureNotice =
        "这次没查成，换个问法再试；也可以直接报题号，我把原题和解析调出来。"

    /// 上一条回答里发出的引用，供「解释第一题」这类追问定位。
    /// 这类问句里的「第一题」不是题库题号，而是上文 [1]。
    private var lastCitations: [QuestionCitation] = []

    init(
        router: any ChatRouting,
        retriever: any ChatRetrieving,
        promptBuilder: any ChatPromptBuilding,
        generator: any ChatGenerating
    ) {
        self.router = router
        self.retriever = retriever
        self.promptBuilder = promptBuilder
        self.generator = generator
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

        let query = request.messages.last?.content ?? ""

        // 题库统计类提问（「江苏省科目一有多少条」）走 SQL 聚合直出，不进检索也不进模型。
        if let statAnswer = await QuestionBankStatistics().answer(for: request) {
            continuation.yield(.text(statAnswer))
            return
        }

        // 解释题目
        if let statAnswer = await ExplainQuestionTool(citations: lastCitations).answer(for: query) {
            continuation.yield(.text(statAnswer))
            return
        }

        let ordinaryRequest = promptBuilder.ordinaryRequest(for: request)
        
        let toolRequired = QwenService.requiresToolCall(for: query)
        if toolRequired {
            SearchQuestionsTool.currentQuestion = query
            let request = ordinaryRequest.replacingSystemPrompt(DrivePrompt.searchArguments)
            await answerWithTool(request: request, continuation: continuation)
            return
        }
        
        var groundedPrompt: QuestionChatPrompt?
        var confidence: RouteConfidence = .grounded
        
        let retrieval = await retriever.retrieve(for: request)
        try Task.checkCancellation()
        if let retrieval {
            do {
                groundedPrompt = try promptBuilder.groundedPrompt(for: request, retrieval: retrieval)
            } catch {
                telemetry.log("[RAG] skip: 提示词构造失败 \(error)")
            }
        } else {
            telemetry.log("[RAG][PromptBuild] skip: no retrieval")
        }
        
        // 置信度
        confidence = RouteConfidence.assess(retrieval, query: query)
        
        var streamRequest = groundedPrompt?.request ?? ordinaryRequest
        
        let smallTalk = ChatRequestPolicy.isSmallTalk(query)
        let route: ChatRoute = smallTalk ? .local :
        router.route(for: streamRequest, confidence: confidence)
        
        switch confidence {
        case .grounded:
            if let groundedPrompt {
                lastCitations = groundedPrompt.citations
                telemetry.log("[RAG][Citations] emit \(groundedPrompt.citations.count) references before text stream")
                continuation.yield(.citations(groundedPrompt.citations))
            }
        case .borderline:
            if route == .local {
                streamRequest = streamRequest.appendingSystemHint(
                    "本次检索到的题库资料与问题的相关性可能较低。若无法据此回答，"
                    + "请直接说明题库中未找到相关内容，不要编造引用编号。")
                telemetry.log("[RAG][Route] appended low-confidence system hint")
            }
        case .outOfDomain:
            // 超纲时端侧不裸答：资料一条都没过阈值，模型只能凭通用常识生成，
            if route == .local, !smallTalk {
                telemetry.log("[RAG][LLM] skip: outOfDomain on device, no grounded sources")
                continuation.yield(.text(Self.outOfDomainNotice))
                return
            }
        }

        let stream = await generator.stream(route: route, request: streamRequest)
        for try await delta in stream {
            try Task.checkCancellation()
            guard !delta.isEmpty else { continue }
            continuation.yield(.text(delta))
        }
        try Task.checkCancellation()
    }

    /// 工具轮：一次参数抽取 + 一次工具执行，正文由工具自己写。
    ///
    /// 这一路没有第二次生成，所以「模型把结果改写错」这类问题不存在。
    /// 失败也不抛给用户：查不到、参数没解出来都只是一句话。
    private func answerWithTool(
        request: StreamRequest,
        continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation
    ) async {
        let started = ContinuousClock.now
        do {
            guard let selection = try await generator.selectTool(request: request) else {
                telemetry.log("[RAG][Tool] no selection: model produced no tool call")
                continuation.yield(.text(Self.toolFailureNotice))
                return
            }
            // 取 ToolInvocationPolicy（Output == String）而不是 any Tool：
            // 只有这一层能把工具结果当字符串交回，any Tool 的 Output 是擦除的。
            guard let tool = QwenService.availableTools
                .compactMap({ $0 as? any ToolInvocationPolicy })
                .first(where: { $0.name == selection.name }) else {
                telemetry.log("[RAG][Tool] unknown tool: \(selection.name)")
                continuation.yield(.text(Self.toolFailureNotice))
                return
            }
            let answer = try await tool.call(argumentsJSON: selection.argumentsJSON)

            telemetry.log("[RAG][Tool] answered by code: name=\(selection.name), "
                + "chars=\(answer.count), elapsed=\(Self.elapsed(since: started))s")
            continuation.yield(.text(answer))
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            telemetry.log("[RAG][Tool] failed: \(error)")
            continuation.yield(.text(Self.toolFailureNotice))
        }
    }

    private static func elapsed(since start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        return String(format: "%.2f", seconds)
    }

   
}
