//
//  QwenService.swift
//  AIAssistant
//

import CoreAI
import CoreAILanguageModels
import Foundation
import FoundationModels

enum AIModelError: LocalizedError {
    case notAvailable
    case modelResourceMissing
    case taskCancelled
    case nonIncrementalResponse
    case repetitiveResponse
    case invalidMessages
    case toolCallingUnavailable
    var errorDescription: String? {
        switch self {
        case .notAvailable: return "系统模型不可用"
        case .modelResourceMissing: return "未找到 Qwen 模型资源"
        case .taskCancelled: return "任务已取消"
        case .nonIncrementalResponse: return "模型返回的文本无法追加"
        case .repetitiveResponse: return "检测到模型连续重复生成，已停止，请重试"
        case .invalidMessages: return "消息列表必须以用户消息结尾"
        case .toolCallingUnavailable: return "当前模型或 tokenizer 未识别出工具调用格式"
        }
    }
}


@available(iOS 27.0, macOS 27.0, *)
actor QwenService {
    private let modelName: String
    private let tools: [any Tool]
    private var coreAIModel: CoreAILanguageModel?
    private var loadTask: Task<CoreAILanguageModel, Error>?
    private var generationTask: Task<Void, Never>?

    init(
        modelName: String = "Qwen2.5-1.5B-Instruct",
        tools: [any Tool] = []
    ) {
        self.modelName = modelName
        self.tools = tools
    }
}

// MARK: - 流式响应

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    func streamDelta(request: StreamRequest, maximumResponseTokens: Int = 2048) -> AsyncThrowingStream<String, Error> {
        // 共享引擎带有可变 KV 状态；新请求先取消并等待上一轮完全退出。
        let previousTask = generationTask
        previousTask?.cancel()
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let previousTask { await previousTask.value }
                var emittedCharacters = 0
                do {
                    try Task.checkCancellation()
                    guard let currentMessage = request.messages.last, currentMessage.role == .user else {
                        throw AIModelError.invalidMessages
                    }

                    let session = try await makeSession(request: request)

                    try Task.checkCancellation()
                    let options = GenerationOptions(
                        temperature: 0.6,
                        maximumResponseTokens: maximumResponseTokens
                    )
                    var responseText = QwenResponseText()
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
    private func makeSession(request: StreamRequest) async throws -> LanguageModelSession {
        try Task.checkCancellation()
        let transcript = makeTranscript(request: request)
        let localModel = try await loadCoreAIModel()
        let supportsTools = localModel.capabilities.contains(.toolCalling)
        guard tools.isEmpty || supportsTools else { throw AIModelError.toolCallingUnavailable }
        return makeToolSession(model: QwenLanguageModel(base: localModel), transcript: transcript, request: request)
    }

    private func makeToolSession<M: LanguageModel>(model: M, transcript: Transcript, request: StreamRequest) -> LanguageModelSession {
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
        print("[Qwen] request: messages=\(request.messages.count), toolMode=\(required ? "required→allowed" : "allowed")")
        return LanguageModelSession(profile: QwenToolProfile(
            model: model, tools: tools, instructions: instructions.joined(separator: "\n"), requiresTool: required
        ), history: history)
    }

    private func makeTranscript(request: StreamRequest) -> Transcript {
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

/// 将累计快照转换为增量，不把回退或改写的文本重复追加到界面。
nonisolated struct QwenResponseText {
    private var emitted: [Unicode.Scalar] = []

    mutating func append(snapshot: String) throws -> String? {
        let current = Array(snapshot.unicodeScalars)
        let common = zip(current, emitted).prefix { $0 == $1 }.count
        if common == current.count { return nil } // 相同快照或旧快照。
        guard common == emitted.count else { throw AIModelError.nonIncrementalResponse }
        guard !Self.hasRepetitiveSuffix(current) else { throw AIModelError.repetitiveResponse }
        let delta = String(String.UnicodeScalarView(current.dropFirst(emitted.count)))
        emitted = current
        return delta
    }

    // 连续八次重复同一短语时停止；纯标点、空白和数字不参与判定。
    private static func hasRepetitiveSuffix(_ text: [Unicode.Scalar]) -> Bool {
        let repetitions = 5
        let maxLength = min(64, text.count / repetitions)
        guard maxLength >= 1 else { return false }
        for length in 1...maxLength {
            let phrase = text.suffix(length)
            guard phrase.contains(where: { CharacterSet.letters.contains($0) }) else { continue }
            let start = text.count - length * repetitions
            if (0..<(length * repetitions)).allSatisfy({
                text[start + $0] == text[text.count - length + $0 % length]
            }) { return true }
        }
        return false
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
            descriptions.append("\(native.domain)(\(native.code)): \(native.localizedDescription), infoKeys=\(native.userInfo.keys.sorted())")
            current = native.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return descriptions.joined(separator: " → ")
    }
}
