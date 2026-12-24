import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatGenerating: Sendable {
    func stream(route: ChatRoute, request: StreamRequest) async -> AsyncThrowingStream<String, Error>
}

/// 统一接入本地与远程流，并处理本地尚未输出时的回退。
@available(iOS 27.0, macOS 27.0, *)
actor ChatGenerator: ChatGenerating {
    private let local: QwenService
    private let remote: RemoteService
    private let telemetry: any ChatTelemetry

    init(local: QwenService, remote: RemoteService, telemetry: any ChatTelemetry) {
        self.local = local
        self.remote = remote
        self.telemetry = telemetry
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

    private func produce(
        route: ChatRoute,
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        try Task.checkCancellation()
        let emission = EmissionState(startedAt: .now)
        switch route {
        case .local:
            do {
                try await streamLocal(request: request, continuation: continuation, emission: emission)
            } catch {
                try rethrowIfNotRecoverable(error, emission: emission)
                telemetry.log("[ServerManager] 本地生成失败，转用远程服务：\(error)")
                try await streamRemote(request: request, continuation: continuation, emission: emission)
            }
        case .remote:
            do {
                try await streamRemote(request: request, continuation: continuation, emission: emission)
            } catch {
                // 云端连不上时不能让用户干等：路由判超纲但网络不可用，回退端侧作答。
                try rethrowIfNotRecoverable(error, emission: emission)
                telemetry.log("[ServerManager] 远程不可用，回退本地：\(error)")
                try await streamLocal(request: request, continuation: continuation, emission: emission)
            }
        }
    }

    /// TTFT 从开始生成到首段非空正文；回退时仍从原请求起点计时。
    private func emit(
        _ delta: String,
        from source: ChatRoute,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        emission: EmissionState
    ) {
        if emission.mark() {
            telemetry.log("[TTFT] source=\(source), time=\(milliseconds(since: emission.startedAt))ms")
        }
        continuation.yield(delta)
    }

    private func milliseconds(since start: ContinuousClock.Instant) -> String {
        let duration = start.duration(to: .now).components
        let value = Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
        return String(format: "%.0f", value)
    }

    /// 已经输出过正文就不能换路拼接，否则两种模型的措辞会接在一起；取消一律向上抛。
    private func rethrowIfNotRecoverable(_ error: Error, emission: EmissionState) throws {
        if Task.isCancelled || error is CancellationError { throw CancellationError() }
        guard !emission.hasEmitted else { throw error }
    }

    private func streamLocal(
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation,
        emission: EmissionState
    ) async throws {
        try Task.checkCancellation()
        let stream = await local.streamDelta(request: request, maximumResponseTokens: 2048)
        for try await delta in stream {
            try Task.checkCancellation()
            guard !delta.isEmpty else { continue }
            emit(delta, from: .local, continuation: continuation, emission: emission)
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
        let stream = await remote.streamChat(request: request)
        for try await payload in stream {
            try Task.checkCancellation()
            let response = await remote.parseDeltaContent(from: payload)
            guard let delta = response?.choices.first?.delta.content, !delta.isEmpty else { continue }
            emit(delta, from: .remote, continuation: continuation, emission: emission)
        }
        try Task.checkCancellation()
        if !emission.hasEmitted { throw ChatGenerationError.emptyResponse }
    }
}

/// 一次请求内「是否已经输出过正文」的状态。只在 ChatGenerator 这个 actor 内串行访问。
@available(iOS 27.0, macOS 27.0, *)
private nonisolated final class EmissionState {
    let startedAt: ContinuousClock.Instant
    private(set) var hasEmitted = false

    init(startedAt: ContinuousClock.Instant) {
        self.startedAt = startedAt
    }

    /// 只有第一次输出返回 true，保证一轮请求只记录一次 TTFT。
    func mark() -> Bool {
        guard !hasEmitted else { return false }
        hasEmitted = true
        return true
    }
}

@available(iOS 27.0, macOS 27.0, *)
private enum ChatGenerationError: LocalizedError {
    case emptyResponse

    var errorDescription: String? { "服务未返回正文" }
}
