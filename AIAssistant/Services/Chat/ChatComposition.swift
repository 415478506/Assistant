import Foundation

/// 在组合入口装配路由、检索和生成；日志由 ChatTelemetry.shared 提供。
@available(iOS 27.0, macOS 27.0, *)
extension ServerManager {
    nonisolated static func live() -> ServerManager {
        let repositoryFactory: @Sendable () async throws -> QuestionRepository = {
            try await MainActor.run { try QuestionRepository.shared() }
        }
        return ServerManager(
            router: ChatRouter(),
            retriever: QuestionRetriever(
                isPrewarmed: { await QwenService.shared.isPrewarmed() },
                repositoryFactory: repositoryFactory
            ),
            promptBuilder: ChatPromptBuilder(),
            generator: ChatGenerator(
                local: QwenService.shared,
                remote: RemoteService()
            )
        )
    }
}
