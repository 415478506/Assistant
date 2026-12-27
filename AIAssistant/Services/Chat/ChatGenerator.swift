import Foundation

/// 模型产出的一次工具调用。只带值类型，方便跨 actor 边界。
///
/// 不直接传 `GeneratedContent`：可发送性未在本工程的 SDK 上验证，
/// 传它的 JSON 表示，接收侧再还原，代价是一次解析。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ToolSelection: Sendable {
    let name: String
    let argumentsJSON: String
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatGenerating: Sendable {
    func stream(route: ChatRoute, request: StreamRequest) async -> AsyncThrowingStream<String, Error>

    /// 只产出一次工具调用，不生成正文。
    /// 不支持参数抽取的实现返回 nil，由调用方降级。
    func selectTool(request: StreamRequest) async throws -> ToolSelection?
}

@available(iOS 27.0, macOS 27.0, *)
extension ChatGenerating {
    /// 远程实现没有工具能力：回退过来的请求只能按普通问答处理。
    func selectTool(request: StreamRequest) async throws -> ToolSelection? { nil }
}

/// 统一接入本地与远程流；本地尚未输出正文时可回退远程。
/// 演示模式下关闭回退：没有后端时宁可给一句中文提示，也不去等 30 秒网络超时。
@available(iOS 27.0, macOS 27.0, *)
actor ChatGenerator: ChatGenerating {
    private let local: QwenService
    private let remote: RemoteService
    private let allowRemoteFallback: @Sendable () -> Bool
    private let telemetry = ChatTelemetry.shared

    init(local: QwenService,
         remote: RemoteService,
         allowRemoteFallback: @escaping @Sendable () -> Bool = { true }) {
        self.local = local
        self.remote = remote
        self.allowRemoteFallback = allowRemoteFallback
    }

    func stream(route: ChatRoute, request: StreamRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await produce(route: route, request: request, continuation: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    /// 工具轮只做参数抽取：这一路不产出正文，所以没有本地失败回退远程这一步
    /// —— 远程没有工具，回退过去只会得到一段不带工具的编造答案。
    func selectTool(request: StreamRequest) async throws -> ToolSelection? {
        try await local.selectTool(request: request)
    }

    private func produce(
        route: ChatRoute,
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        let emission = EmissionState()
        switch route {
        case .local:
            do {
                try await streamLocal(request: request, continuation: continuation, emission: emission)
            } catch {
                try rethrowIfCancelled(error)
                guard !emission.hasEmitted else { throw error }
                guard allowRemoteFallback() else {
                    telemetry.log("[ServerManager] 演示模式：本地失败且不回退远程：\(error)")
                    throw ChatGenerationError.localUnavailable
                }
                telemetry.log("[ServerManager] 本地生成失败，转用远程服务：\(error)")
                try await streamRemote(request: request, continuation: continuation, emission: emission)
            }
        case .remote:
            do {
                try await streamRemote(request: request, continuation: continuation, emission: emission)
            } catch {
                try rethrowIfCancelled(error)
                telemetry.log("[ServerManager] 远程不可用，回退本地：\(error)")
                throw error
            }
        }
    }

    /// 取消请求时不切换服务。
    private func rethrowIfCancelled(_ error: Error) throws {
        if Task.isCancelled || error is CancellationError { throw CancellationError() }
    }

    private func streamLocal(
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        emission: EmissionState
    ) async throws {
        try Task.checkCancellation()
        telemetry.logPrompt(request)
        telemetry.log("[RAG][LLM] handoff: route=local, messages=\(request.messages.count)")
        let stream = await local.streamDelta(request: request, maximumResponseTokens: 2048)
        for try await delta in stream {
            try Task.checkCancellation()
            guard !delta.isEmpty else { continue }
            emission.hasEmitted = true
            continuation.yield(delta)
        }
        try Task.checkCancellation()
        if !emission.hasEmitted { throw ChatGenerationError.emptyResponse }
    }

    private func streamRemote(
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        emission: EmissionState
    ) async throws {
        try Task.checkCancellation()
        telemetry.logPrompt(request)
        telemetry.log("[RAG][LLM] handoff: route=remote, messages=\(request.messages.count)")
        let stream = await remote.streamChat(request: request)
        for try await payload in stream {
            try Task.checkCancellation()
            let response = await remote.parseDeltaContent(from: payload)
            guard let delta = response?.choices.first?.delta.content, !delta.isEmpty else { continue }
            emission.hasEmitted = true
            continuation.yield(delta)
        }
        try Task.checkCancellation()
        if !emission.hasEmitted { throw ChatGenerationError.emptyResponse }
    }
}

/// 记录本次请求是否已输出过正文，避免本地出错后拼接远程正文。
@available(iOS 27.0, macOS 27.0, *)
private nonisolated final class EmissionState {
    var hasEmitted = false
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ChatGenerationError: LocalizedError {
    case emptyResponse
    /// 本地失败且明确不允许回退远程（演示模式 / 离线）。
    case localUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyResponse: return "服务未返回正文"
        case .localUnavailable: return "端侧未返回正文，且不允许回退远程"
        }
    }
}

/// 面向用户的一句话失败文案。
///
/// 界面只显示这里的一句话；原始错误（NSError 域、状态码、解码细节）只进 debugLog。
/// 演示现场被问“为什么答不出来”时看日志，屏幕上永远不出现技术栈信息。
nonisolated enum ChatFailureNotice {
    static let generic = "回答暂时不可用，请稍后再试。"

    static func message(for error: any Error) -> String {
        if let error = error as? AIModelError {
            switch error {
            case .modelResourceMissing: return "端侧模型资源缺失，暂时无法在本机作答。"
            case .toolCallingUnavailable: return "当前模型不支持工具调用，暂时无法作答。"
            case .repetitiveResponse: return "回答被中断，请换个问法再试。"
            default: return generic
            }
        }
        if let error = error as? ChatGenerationError {
            switch error {
            case .localUnavailable: return "端侧暂时无法作答，请稍后再试。"
            case .emptyResponse: return "没有得到回答，请重新提问。"
            }
        }
        if error is ChatStreamError {
            return "联网回答暂时不可用，请稍后再试。"
        }
        return generic
    }
}
