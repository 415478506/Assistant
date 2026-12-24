import Foundation

/// 生产依赖只在组合入口创建；ServerManager 本身没有服务单例。
@available(iOS 27.0, macOS 27.0, *)
extension ServerManager {
    nonisolated static func live() -> ServerManager {
        let telemetry = DebugChatTelemetry()
        return ServerManager(
            router: ChatRouter(),
            retriever: QuestionRetriever(
                isPrewarmed: { await QwenService.shared.isPrewarmed() },
                repositoryFactory: { try await MainActor.run { try QuestionRepository.shared() } },
                telemetry: telemetry
            ),
            promptBuilder: ChatPromptBuilder(),
            generator: ChatGenerator(
                local: QwenService.shared,
                remote: RemoteService(),
                telemetry: telemetry
            ),
            telemetry: telemetry
        )
    }
}
