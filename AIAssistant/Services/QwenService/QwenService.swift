//
//  QwenService.swift
//  AIAssistant
//

import CoreAI
import CoreAILanguageModels
import Foundation
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
actor QwenService {
    
    /// 端侧可用工具。提成 static 常量：路由层要在发起生成之前就判断本轮是否必须调工具，
    /// 必须和 session 构造读到同一份列表，否则两处判定可能不一致。
    ///
    /// 这里只放 `search_questions`：它是唯一一个「工具名和参数都由模型生成」的工具。
    /// `get_question` 故意不在列表里 —— 题号能用正则从原话抽出来，代码直答更稳，
    /// 0.6B 转述题库原文会套判断题模板并编造引用编号。
    nonisolated static let availableTools: [any Tool] = [SearchQuestionsTool()]
    
    /// 进程内唯一的本地推理实例：模型只加载一次，请求共享同一份 KV 状态。
    nonisolated static let shared = QwenService(
        modelName: "qwen3_0_6b_mixed_4bit_8bit_static",
        tools: availableTools
    )

    private let modelName: String
    private let tools: [any Tool]
    private var coreAIModel: CoreAILanguageModel?
    private var loadTask: Task<CoreAILanguageModel, Error>?
    private var generationTask: Task<Void, Never>?

    private init(
        modelName: String,
        tools: [any Tool]
    ) {
        self.modelName = modelName
        self.tools = tools
    }
    
    /// 本轮是否必须调用工具。命中说明这是「帮我找几道关于爆胎的题」这类条件找题的请求：
    /// 句子里只有主题词和筛选条件，没有可检索的完整问句形态，模型必须先调
    /// `search_questions` 把条件填成参数，再由代码查库 —— 工具一次都不会被「猜」掉。
    nonisolated static func requiresToolCall(for query: String) -> Bool {
        let required = ToolRequirement.requiresTool(for: query, tools: availableTools)
        return required
    }
}

// MARK: - 流式响应

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    func streamDelta(request: StreamRequest, maximumResponseTokens: Int = 512) -> AsyncThrowingStream<String, Error> {
        // 共享引擎带有可变 KV 状态；新请求先取消并等待上一轮完全退出。
        let previousTask = generationTask
        previousTask?.cancel()
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let previousTask { await previousTask.value }
                
                var debugText = ""
                
                var responseText = QwenResponseText()
                do {
                    try Task.checkCancellation()
                    guard let currentMessage = request.messages.last, currentMessage.role == .user else {
                        throw AIModelError.invalidMessages
                    }

                    let session = try await makeSession(request: request)

                    try Task.checkCancellation()
                    let options = GenerationOptions(
                        temperature: 0.5,
                        maximumResponseTokens: maximumResponseTokens
                    )
                    let responseStart = ContinuousClock.now
                    for try await snapshot in session.streamResponse(to: currentMessage.content, options: options) {
                        try Task.checkCancellation()
                        if let delta = try responseText.append(snapshot: snapshot.content) {
                            continuation.yield(delta)
                            debugText += delta
                        }
                    }

                    debugLog("[Qwen] response completed: \(debugText), \(elapsedSeconds(since: responseStart))s")
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        debugLog("[Qwen] response failed: \(errorSummary(error))")
                        continuation.finish(throwing: error)
                    }
                }
            }
            generationTask = task
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

// MARK: - 模型资源与生命周期

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    /// 提前把本地模型加载好。首次加载要为 Neural Engine 特化编译（耗时较长），
    /// 由 App 启动任务触发，聊天请求复用同一实例及其加载任务。
    func prewarm() async {
        // 加载失败由加载器记录；下次请求可以重试。
        _ = try? await loadCoreAIModel()
    }

    /// 模型已加载并保留在内存中时为 true；加载中、失败或释放后为 false。
     func isPrewarmed() -> Bool {
        coreAIModel != nil
    }

    private var localModelURL: URL? {
        // 模型目录可能以 `<name>.bundle` 形式放进包（Xcode 会整包拷贝），也可能是不带后缀的目录。
        Bundle.main.url(forResource: modelName, withExtension: "bundle")
            ?? Bundle.main.url(forResource: modelName, withExtension: nil)
    }

    private func loadCoreAIModel() async throws -> CoreAILanguageModel {
        if let model = coreAIModel { return model }
        if let loadTask { return try await loadTask.value }
        guard let modelURL = localModelURL else {
            debugLog("[Qwen] model resource missing: \(modelName)")
            throw AIModelError.modelResourceMissing
        }
        let task = Task {
            let start = ContinuousClock.now
            let os = ProcessInfo.processInfo.operatingSystemVersionString
            do {
                debugLog("[Qwen] loading model: \(modelURL.lastPathComponent)")
                try Task.checkCancellation()
                let model = try await CoreAILanguageModel(
                    resourcesAt: modelURL,
                    mode: .eager
                )
                debugLog("[Qwen] model ready: \(elapsedSeconds(since: start))s, tools=\(tools.map { $0.name })")
                return model
            } catch {
                debugLog("[Qwen] model load failed: elapsed=\(elapsedSeconds(since: start))s, "
                    + "OS=\(os), error=\(errorSummary(error))")
                throw error
            }
        }
        loadTask = task
        do {
            let model = try await task.value
            coreAIModel = model
            loadTask = nil
            return model
        } catch {
            loadTask = nil
            throw error
        }
    }

    func releaseModel() async {
        let activeGeneration = generationTask
        activeGeneration?.cancel()
        if let activeGeneration { await activeGeneration.value }
        generationTask = nil
        loadTask?.cancel()
        loadTask = nil
        coreAIModel?.unload()
        coreAIModel = nil
    }
}

// MARK: - 工具参数抽取

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    /// 只产出一次工具调用，不生成正文。
    ///
    /// 这是本工程里 Function Calling 的全部形态：模型只负责把自然语言映射成
    /// schema 约束下的参数；工具执行和正文都由代码完成。工具轮因此完全不进会话的
    /// 生成循环 —— 也就没有「工具执行完再生成一次」这一环。
    func selectTool(request: StreamRequest) async throws -> ToolSelection? {
        try Task.checkCancellation()
        let activeTools = ToolRequirement.requiredTools(
            for: request.messages.last?.content ?? "", tools: tools)
        guard !activeTools.isEmpty else { return nil }

        let schema = try QwenToolCallSchema.make(tools: activeTools)
        let localModel = try await loadCoreAIModel()
        let session = makeSession(model: localModel,
                                  transcript: makeTranscript(request: request, dropLast: false),
                                  request: request)
        let started = ContinuousClock.now
        let selection = try await session.respond(
            to: "根据最后一个用户问题，从以下工具选择一个，依据工具说明生成符合 schema 的参数。\n"
                + activeTools.map { "\($0.name)：\($0.description)" }.joined(separator: "\n"),
            schema: schema,
            options: GenerationOptions(temperature: 0.5, maximumResponseTokens: 256,
                                       toolCallingMode: .disallowed),
            // Qwen 模板要靠 prompt 里的 schema 才知道该输出什么结构；
            // 思考必须关掉，否则 JSON 前面会先吐一段思考文本，结构化解码直接失败。
            contextOptions: ContextOptions(includeSchemaInPrompt: true, reasoningLevel: .custom("none"))
        )
        try Task.checkCancellation()
        let name = try selection.content.value(String.self, forProperty: "name")
        guard activeTools.contains(where: { $0.name == name }) else {
            throw ToolSelectionError.unknownTool(name)
        }
        let arguments = try selection.content.value(GeneratedContent.self, forProperty: "arguments")
        debugLog("[Tool] select: name=\(name), args=\(arguments.jsonString), "
            + "elapsed=\(elapsedSeconds(since: started))s")
        return ToolSelection(name: name, argumentsJSON: arguments.jsonString)
    }
}

// MARK: - 会话与历史消息

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {

    private func makeSession(request: StreamRequest) async throws -> LanguageModelSession {
        try Task.checkCancellation()
        let localModel = try await loadCoreAIModel()
        return makeSession(model: localModel,
                           transcript: makeTranscript(request: request, dropLast: true),
                           request: request)
    }

    /// 会话里不再挂工具：工具轮走 `selectTool`，普通问答本来也不需要工具定义。
    private func makeSession<M: LanguageModel>(model: M, transcript: Transcript,
                                              request: StreamRequest) -> LanguageModelSession {
        var instructions: [String] = []
        let history = transcript.filter { entry in
            if case .instructions(let value) = entry {
                instructions += value.segments.compactMap { segment in
                    if case .text(let text) = segment { return text.content }
                    return nil
                }
                return false
            }
            return true
        }
        debugLog("[Qwen] request: messages=\(request.messages.count)")
        return LanguageModelSession(profile: QwenToolProfile(
            model: model, instructions: instructions.joined(separator: "\n")
        ), history: history)
    }

    /// `dropLast`：普通问答时最后一条用户消息要作为 `respond(to:)` 的输入单独传，
    /// 不能再进 history，否则同一句话既在历史里又在输入里。
    /// 参数抽取时反过来 —— 用户原话必须留在历史里，`respond` 传的是抽取指令。
    private func makeTranscript(request: StreamRequest, dropLast: Bool) -> Transcript {
        var entries: [Transcript.Entry] = []
        let messages = dropLast ? Array(request.messages.dropLast()) : request.messages
        for message in messages {
            let segments: [Transcript.Segment] = [.text(.init(content: message.content))]
            switch message.role {
            case .system:
                entries.append(.instructions(.init(segments: segments, toolDefinitions: [])))
            case .user:
                entries.append(.prompt(.init(segments: segments)))
            case .assistant:
                entries.append(.response(.init(assetIDs: [], segments: segments)))
            }
        }
        return Transcript(entries: entries)
    }
}

// MARK: - 日志格式

@available(iOS 27.0, macOS 27.0, *)
private extension QwenService {
    func elapsedSeconds(since start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        return String(format: "%.2f", seconds)
    }

    func errorSummary(_ error: any Error) -> String {
        var current: NSError? = error as NSError
        var descriptions: [String] = []
        for _ in 0..<4 {
            guard let native = current else { break }
            var description = "\(native.domain)(\(native.code)): \(native.localizedDescription), infoKeys=\(native.userInfo.keys.sorted())"
            if let debugDescription = native.userInfo[NSDebugDescriptionErrorKey] as? String {
                description += ", debug=\(debugDescription)"
            }
            if let codingPath = native.userInfo["NSCodingPath"] {
                description += ", codingPath=\(codingPath)"
            }
            descriptions.append(description)
            current = native.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return descriptions.joined(separator: " → ")
    }
    
}
