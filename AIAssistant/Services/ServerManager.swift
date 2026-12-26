import Foundation

/// 只编排一次请求；路由、检索、提示词、生成和日志均由注入部件负责。
@available(iOS 27.0, macOS 27.0, *)
actor ServerManager {
    private let router: any ChatRouting
    private let statistics: any ChatStatisticsAnswering
    private let retriever: any ChatRetrieving
    private let promptBuilder: any ChatPromptBuilding
    private let generator: any ChatGenerating
    private let telemetry = ChatTelemetry.shared

    /// 题库没有对应原题时的统一说法。端侧不许凭常识编答案：
    /// 编出来的内容没有可溯源的条目，演示时经不起追问。
    private static let outOfDomainNotice =
        "题库里没有和这个问题对应的原题，我不替它编一个答案。可以换个问法，或者直接报题号，我把原题和解析调出来。"

    /// 上一条回答里发出的引用，供「解释第一题」这类追问定位。
    /// 这类问句里的「第一题」不是题库题号，而是上文 [1]。
    private var lastCitations: [QuestionCitation] = []

    init(
        router: any ChatRouting,
        statistics: any ChatStatisticsAnswering = QuestionBankStatistics(),
        retriever: any ChatRetrieving,
        promptBuilder: any ChatPromptBuilding,
        generator: any ChatGenerating
    ) {
        self.router = router
        self.statistics = statistics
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
        if let statAnswer = await statistics.answer(for: request) {
            continuation.yield(.text(statAnswer))
            return
        }

        // 第一类工具请求：题号 / 引用。答案在库里是确定的，代码直答，不进检索也不进模型。
        // 之前是「先检索再判工具」，检索把一道不相干的题塞进 prompt，
        // 模型就照着资料里的「题号」去调工具（实测问引用 [1] 浙江摩托车，答成重庆自行车题）。
        if GetQuestionTool().requiresInvocation(for: query) {
            if let id = citedQuestionID(for: query),
               let answer = try? await GetQuestionTool.directAnswer(for: "题号 \(id)") {
                telemetry.log("[RAG][Citation] explain: id=\(id)")
                continuation.yield(.text(answer))
                return
            }
            if let answer = try? await GetQuestionTool.directAnswer(for: query) {
                telemetry.log("[RAG][Tool] direct: answer from bank, no retrieve")
                continuation.yield(.text(answer))
                return
            }
            telemetry.log("[RAG][Tool] requiresToolCall=true, query=\(String(reflecting: query)), no id in turn")
        }

        // 第二类工具请求：条件找题（「帮我找几道关于爆胎的题」「科一里超速的有哪些」）。
        // 与第一类的区别就在参数：题号能用正则抽，主题 / 地区 / 科目只能由模型读原话填，
        // 所以这一轮必须把请求交给模型去调 search_questions，代码不替它猜。
        // 同样不检索：向量资料会把模型带成照着资料里的题号调工具。
        let toolRequired = QwenService.requiresToolCall(for: query)
        if toolRequired {
            // 工具里只有模型填的参数，校验和兜底需要第二份参照：本轮原话。
            SearchQuestionsTool.currentQuestion = query
            telemetry.log("[RAG][Tool] turn=search_questions, args come from model, retrieve skipped")
        }

        let ordinaryRequest = promptBuilder.ordinaryRequest(for: request)
        telemetry.log("[RAG][Server] ordinaryRequest messages=\(ordinaryRequest.messages.count)")

        // 要调用工具的轮次不检索：向量资料只会让模型把资料里的题号当成用户的题号。
        var retrieval: QuestionRetrieval?
        var groundedPrompt: QuestionChatPrompt?
        var confidence: RouteConfidence = .grounded
        if toolRequired {
            telemetry.log("[RAG][Retrieve] skip: tool-required turn")
        } else {
            retrieval = await retriever.retrieve(for: request)
            telemetry.log("[RAG][Server] retrieval=\(retrieval == nil ? "none" : "available")")
            if let retrieval {
                do {
                    groundedPrompt = try promptBuilder.groundedPrompt(for: request, retrieval: retrieval)
                } catch {
                    telemetry.log("[RAG] skip: 提示词构造失败 \(error)")
                }
            } else {
                telemetry.log("[RAG][PromptBuild] skip: no retrieval")
            }
            confidence = RouteConfidence.assess(retrieval, query: query)
        }

        // 超纲时不能把题库资料塞进提示词：那些命中只是双塔模型的最近邻，不是答案。
        let useGrounding = confidence != .outOfDomain
        let groundedRequest: StreamRequest? = useGrounding ? groundedPrompt?.request : nil
        let baseRequest = groundedRequest ?? ordinaryRequest
        telemetry.log("[RAG][Grounding] confidence=\(confidence), useGrounding=\(useGrounding), promptReady=\(groundedPrompt != nil), selected=\(groundedRequest == nil ? "ordinary" : "grounded")")

        let route: ChatRoute = toolRequired
            ? .local
            : router.route(for: baseRequest, confidence: confidence)
        if toolRequired {
            telemetry.log("[RAG][Route] tool required: override route to local")
        }

        // 依据偏弱但仍在端侧作答时，明确告诉模型别硬套题库编号。
        var modelRequest = baseRequest
        if toolRequired {
            // 工具路径换掉通用助教指令（不等同于叠加）：tutor 限 60 字、不许列条目，
            // 与「把命中的几道题逐条列出来」直接冲突，两份并存时模型只执行靠前那份。
            modelRequest = baseRequest.replacingSystemPrompt(DrivePrompt.search)
            telemetry.log("[RAG][Tool] prompt=DrivePrompt.search")
        }
        if confidence == .borderline, route == .local {
            modelRequest = baseRequest.appendingSystemHint(
                "本次检索到的题库资料与问题的相关性可能较低。若无法据此回答，"
                + "请直接说明题库中未找到相关内容，不要编造引用编号。")
            telemetry.log("[RAG][Route] appended low-confidence system hint")
        }

        telemetry.log("[RAG][Route] route=\(route), toolRequired=\(toolRequired), confidence=\(confidence), bestDistance=\(retrieval?.matches.first.map { String(format: "%.4f", $0.distance) } ?? "-"), highConfidenceDistance=\(RAGConfiguration.highConfidenceDistance)")

        if let groundedPrompt, useGrounding {
            // 记下来，下一轮「解释第一题」要知道 [1] 是哪道题。
            lastCitations = groundedPrompt.citations
            telemetry.log("[RAG][Citations] emit \(groundedPrompt.citations.count) references before text stream")
            continuation.yield(.citations(groundedPrompt.citations))
        } else {
            telemetry.log("[RAG][Citations] none")
        }

        // 超纲时端侧不裸答：资料一条都没过阈值，模型只能凭通用常识生成，
        // 这种答案在题库里找不到条目，无法溯源（实测「左拐开什么灯」被直接答了一句）。
        if route == .local, confidence == .outOfDomain {
            telemetry.log("[RAG][LLM] skip: outOfDomain on device, no grounded sources")
            continuation.yield(.text(Self.outOfDomainNotice))
            return
        }

        let stream = await generator.stream(route: route, request: modelRequest)
        for try await delta in stream {
            try Task.checkCancellation()
            guard !delta.isEmpty else { continue }
            continuation.yield(.text(delta))
        }
        try Task.checkCancellation()
    }

    /// 「解释第一题」「题目二讲一下」「引用 3」→ 上一条回答里第 N 条引用的真实题号。
    /// 这类问句里的「第一题」不是题库题号，而是上文 [1]，所以只在上轮引用里找。
    private func citedQuestionID(for query: String) -> Int64? {
        // 必须先有「题 / 道 / 引用」这类词，否则「第一次开车」会被当成引用 1。
        guard query.contains("题") || query.contains("道") || query.contains("引用") else { return nil }
        let chinese: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5]
        let text = query.replacingOccurrences(of: " ", with: "")
        for marker in ["题目", "第", "引用"] {
            guard let range = text.range(of: marker),
                  let first = text[range.upperBound...].first else { continue }
            guard let index = chinese[first] ?? first.wholeNumberValue,
                  (1...5).contains(index),
                  lastCitations.indices.contains(index - 1) else { continue }
            return lastCitations[index - 1].question.id
        }
        return nil
    }
}
