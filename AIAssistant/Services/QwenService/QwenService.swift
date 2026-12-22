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
    /// 进程内唯一的本地推理实例：模型只加载一次，请求共享同一份 KV 状态。
    nonisolated static let shared = QwenService(
        modelName: "qwen2_5_1_5b_instruct_4bit_weight_palettized_group8_static",
        tools: [CurrentTimeTool(), PickQuestionsTool()]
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
}

// MARK: - 流式响应

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    func streamDelta(request: StreamRequest, maximumResponseTokens: Int = 2048,
                     useTools: Bool = true) -> AsyncThrowingStream<String, Error> {
        // 共享引擎带有可变 KV 状态；新请求先取消并等待上一轮完全退出。
        let previousTask = generationTask
        previousTask?.cancel()
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let previousTask { await previousTask.value }
                var emittedCharacters = 0
                var responseText = QwenResponseText()
                do {
                    try Task.checkCancellation()
                    guard let currentMessage = request.messages.last, currentMessage.role == .user else {
                        throw AIModelError.invalidMessages
                    }

                    let session = try await makeSession(request: request, useTools: useTools)

                    try Task.checkCancellation()
                    let options = GenerationOptions(
                        temperature: 0.6,
                        maximumResponseTokens: maximumResponseTokens
                    )
                    let responseStart = ContinuousClock.now
                    for try await snapshot in session.streamResponse(to: currentMessage.content, options: options) {
                        try Task.checkCancellation()
                        if let delta = try responseText.append(snapshot: snapshot.content) {
                            continuation.yield(delta)
                            emittedCharacters += delta.count
                        }
                    }

                    print("[Qwen] response completed: \(emittedCharacters) chars, \(elapsedSeconds(since: responseStart))s")
                    continuation.finish()
                } catch {

                    if Task.isCancelled {
                        print("[Qwen] response cancelled: \(emittedCharacters) chars")
                        continuation.finish()
                    } else {
                        if let repetition = responseText.detectedRepetition {
                            print("[Qwen] repetitive suffix: unitScalars=\(repetition.unitScalarCount), "
                                + "repetitions=\(repetition.repetitions), "
                                + "repeatedScalars=\(repetition.repeatedScalarCount), emittedCharacters=\(emittedCharacters)")
                        }
                        print("[Qwen] response failed: \(errorSummary(error))")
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

    private var localModelURL: URL? {
        // 模型目录可能以 `<name>.bundle` 形式放进包（Xcode 会整包拷贝），也可能是不带后缀的目录。
        Bundle.main.url(forResource: modelName, withExtension: "bundle")
            ?? Bundle.main.url(forResource: modelName, withExtension: nil)
    }

    private func loadCoreAIModel() async throws -> CoreAILanguageModel {
        if let model = coreAIModel { return model }
        if let loadTask { return try await loadTask.value }
        guard let modelURL = localModelURL else {
            print("[Qwen] model resource missing: \(modelName)")
            throw AIModelError.modelResourceMissing
        }
        let task = Task {
            let start = ContinuousClock.now
            let stage = "模型初始化（tokenizer、引擎及 warmup）"
            do {
                print("[Qwen] loading model: \(modelURL.lastPathComponent)")
                try Task.checkCancellation()
                let model = try await CoreAILanguageModel(
                    resourcesAt: modelURL,
                    mode: .eager
                )
                print("[Qwen] model ready: \(elapsedSeconds(since: start))s, tools=\(tools.map { $0.name })")
                return model
            } catch {
                print("[Qwen] model load failed: stage=\(stage), elapsed=\(elapsedSeconds(since: start))s, OS=\(ProcessInfo.processInfo.operatingSystemVersionString), error=\(errorSummary(error))")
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

// MARK: - 会话与历史消息

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    private func makeSession(request: StreamRequest, useTools: Bool) async throws -> LanguageModelSession {
        try Task.checkCancellation()
        let availableTools: [any Tool] = useTools ? tools : []
        let requiredTools = ToolRequirement.requiredTools(
            for: request.messages.last?.content ?? "", tools: availableTools
        )
        // required 只保证调用工具；候选集还需限制到当前请求实际匹配的工具。
        let activeTools = requiredTools.isEmpty ? availableTools : requiredTools
        let transcript = makeTranscript(request: request, tools: activeTools)
        let localModel = try await loadCoreAIModel()
        let supportsTools = localModel.capabilities.contains(.toolCalling)
        guard activeTools.isEmpty || supportsTools else { throw AIModelError.toolCallingUnavailable }
        return makeToolSession(model: QwenLanguageModel(base: localModel), transcript: transcript,
                               request: request, tools: activeTools)
    }

    private func makeToolSession<M: LanguageModel>(model: M, transcript: Transcript,
                                                  request: StreamRequest, tools: [any Tool]) -> LanguageModelSession {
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
        let required = ToolRequirement.requiresTool(
            for: request.messages.last?.content ?? "", tools: tools
        )
        let mode = tools.isEmpty ? "disallowed"
            : (required ? (tools.count == 1 ? "required→disallowed" : "required→allowed") : "allowed")
        print("[Qwen] request: messages=\(request.messages.count), tools=\(tools.count), "
            + "toolNames=\(tools.map { $0.name }), toolMode=\(mode)")
        return LanguageModelSession(profile: QwenToolProfile(
            model: model, tools: tools, instructions: instructions.joined(separator: "\n"), requiresTool: required
        ), history: history)
    }

    private func makeTranscript(request: StreamRequest, tools: [any Tool]) -> Transcript {
        var entries: [Transcript.Entry] = []
        for message in request.messages.dropLast() {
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
        if !tools.isEmpty {
            let toolInstructions: Transcript.Segment = .text(.init(content:
                "实时信息和业务数据先调用工具，按结果回答；失败如实说明，不编造。普通对话直接回答。"
            ))
            if case .instructions = entries.first {
                // 合并到同一条系统消息中，避免模型模板覆盖工具定义。
                if case .instructions(let instructions) = entries.removeFirst() {
                    entries.insert(.instructions(.init(
                        segments: instructions.segments + [toolInstructions],
                        toolDefinitions: instructions.toolDefinitions
                    )), at: 0)
                }
            } else {
                entries.insert(.instructions(.init(segments: [toolInstructions], toolDefinitions: [])), at: 0)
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
