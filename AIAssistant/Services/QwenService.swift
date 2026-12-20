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
    case invalidMessages
    var errorDescription: String? {
        switch self {
        case .notAvailable: return "系统模型不可用"
        case .modelResourceMissing: return "未找到 Qwen 模型资源"
        case .taskCancelled: return "任务已取消"
        case .nonIncrementalResponse: return "模型返回的文本无法追加"
        case .invalidMessages: return "消息列表必须以用户消息结尾"
        }
    }
}

@available(iOS 27.0, macOS 27.0, *)
actor QwenService {
    private let modelName: String
    private var coreAIModel: CoreAILanguageModel?
    private var loadTask: Task<CoreAILanguageModel, Error>?

    init(
        modelName: String = "qwen2_5_1_5b_instruct_4bit_weight_palettized_group8_static"
    ) {
        self.modelName = modelName
    }

    func streamDelta(request: StreamRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var stage = "session preparation"
                var snapshots = 0
                var emittedCharacters = 0
                do {
                    try Task.checkCancellation()
                    guard let currentMessage = request.messages.last, currentMessage.role == .user else {
                        throw AIModelError.invalidMessages
                    }

                    let session = try await makeSession(request: request)

                    let options = GenerationOptions(
                        temperature: 0.6,
                        maximumResponseTokens: 4096
                    )

                    // 会话会应用模型的聊天模板，当前问题只传原文。
                    var emitted = ""
                    stage = "response generation"
                    print("[Qwen] starting response, messages=\(request.messages.count), promptCharacters=\(currentMessage.content.count)")
                    for try await snapshot in session.streamResponse(
                        to: currentMessage.content,
                        options: options
                    ) {
                        try Task.checkCancellation()
                        snapshots += 1
                        let content = snapshot.content
                        // 组合字符可能跨快照到达。按标量追加，忽略相同或回退的快照。
                        let scalars = content.unicodeScalars
                        let common = zip(scalars, emitted.unicodeScalars).prefix { $0 == $1 }.count
                        let delta = String(scalars.dropFirst(common))
                        guard !delta.isEmpty else { continue }
                        continuation.yield(delta)
                        emittedCharacters += delta.count
                        emitted = content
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
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// 提前把本地模型加载好。首次加载要为 Neural Engine 特化编译（耗时较长），
    /// 放在进入聊天界面时启动，避免用户第一条消息时长时间无响应。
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
                let model = try await CoreAILanguageModel(
                    resourcesAt: modelURL,
                    mode: .lazy,
                    kvCacheStrategy: .auto
                )
              
                print("[Qwen] tokenizer ready, loading and warming inference engine")
                // lazy 初始化不会创建引擎。显式加载成功后才能缓存为就绪模型。
                try await model.load()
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

    func releaseModel() {
        loadTask?.cancel()
        loadTask = nil
        coreAIModel?.unload()
        coreAIModel = nil
    }
}
