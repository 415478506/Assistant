//
//  QwenService.swift
//  AIAssistant
//

import CoreAI
import CoreAILanguageModels
import Foundation
import FoundationModels

@Generable
struct Answer {
    @Guide(description: "回答内容")
    let content: String
    @Guide(description: "是否需要调用工具")
    let needTool: Bool
    @Guide(description: "工具名称，不需要时为空")
    let toolName: String?
}

enum AIModelError: LocalizedError {
    case notAvailable
    case modelResourceMissing
    case taskCancelled
    case nonIncrementalResponse
    case repetitiveResponse
    case invalidMessages
    var errorDescription: String? {
        switch self {
        case .notAvailable: return "系统模型不可用"
        case .modelResourceMissing: return "未找到 Qwen 模型资源"
        case .taskCancelled: return "任务已取消"
        case .nonIncrementalResponse: return "模型返回的文本无法追加"
        case .repetitiveResponse: return "检测到模型连续重复生成，已停止，请重试"
        case .invalidMessages: return "消息列表必须以用户消息结尾"
        }
    }
}


@available(iOS 27.0, macOS 27.0, *)
actor QwenService {
    private let modelName: String
    private var coreAIModel: CoreAILanguageModel?
    private var loadTask: Task<CoreAILanguageModel, Error>?
    private var generationTask: Task<Void, Never>?

    init(
        modelName: String = "Qwen2.5-1.5B-Instruct"
    ) {
        self.modelName = modelName
    }
}

// MARK: - 流式响应

@available(iOS 27.0, macOS 27.0, *)
extension QwenService {
    func streamDelta(request: StreamRequest) -> AsyncThrowingStream<String, Error> {
        // 共享引擎带有可变 KV 状态；新请求先取消并等待上一轮完全退出。
        let previousTask = generationTask
        previousTask?.cancel()
        return AsyncThrowingStream { continuation in
            let task = Task {
                if let previousTask { await previousTask.value }
                var snapshots = 0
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
                        maximumResponseTokens: 2048
                    )

                    // 会话会应用模型的聊天模板，当前问题只传原文。
                    var responseText = QwenResponseText()

                    print("[Qwen] starting response, messages=\(request.messages.count), promptCharacters=\(currentMessage.content.count)")
                    for try await snapshot in session.streamResponse(
                        to: currentMessage.content,
                        generating: Answer.self,
                        options: options,
                    ) {
                        try Task.checkCancellation()
                        snapshots += 1
                        let answer = snapshot.content
                        print("[Qwen] response \(snapshot)")
                        guard let delta = try responseText.append(snapshot: answer.content ?? "") else { continue }
                        continuation.yield(delta)
                        emittedCharacters += delta.count
                    }

                    print("[Qwen] response finished, snapshots=\(snapshots), characters=\(emittedCharacters)")
                    continuation.finish()
                } catch {

                    if Task.isCancelled {
                        continuation.finish()
                    } else {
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
        if case .available = SystemLanguageModel.default.availability { return }
        do {
            _ = try await loadCoreAIModel()
        } catch {
            print("error: \(error)")
            print("localizedDescription: \(error.localizedDescription)")
            print("mirror: \(Mirror(reflecting: error))")

        }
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
            throw AIModelError.modelResourceMissing
        }
        let task = Task {
            let start = ContinuousClock.now
            do {
                print("[Qwen] opening model at \(modelURL.path)")
                print("[Qwen] initializing tokenizer")
                let model = try await CoreAILanguageModel(
                    resourcesAt: modelURL,
                    mode: .eager
                )
                print("[Qwen] engine ready in \(start.duration(to: .now))")
                return model
            } catch {
                print("error: \(error)")
                print("localizedDescription: \(error.localizedDescription)")
                print("mirror: \(Mirror(reflecting: error))")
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
        let systemModel = SystemLanguageModel.default
        let useSystemModel: Bool
        if case .available = systemModel.availability {
            useSystemModel = true
        } else {
            useSystemModel = false
        }
        let transcript = makeTranscript(request: request)

        if useSystemModel {
            print("[Qwen] backend = SystemLanguageModel")
            return LanguageModelSession(model: systemModel, transcript: transcript)
        }

        print("[Qwen] backend = CoreAI, kvCacheStrategy=auto")
        let localModel = try await loadCoreAIModel()
        return LanguageModelSession(model: localModel, transcript: transcript)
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
