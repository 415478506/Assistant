import Foundation

/// 启动时检查题目向量索引：题库、模板与模型都没变时直接跳过，只在需要时后台同步。
@MainActor
final class QuestionIndexCoordinator {
    private static let signatureKey = "questionVectorIndex.signature"

    private let defaults: UserDefaults
    private var isRunning = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        do {
            let repository = try QuestionRepository.shared()
            let signature = try await repository.indexSignature()
            let indexedCount = try await repository.indexedQuestionCount()
            if indexedCount > 0, defaults.string(forKey: Self.signatureKey) == signature {
                debugLog("[QuestionIndex] skip: \(indexedCount) 条向量已是最新")
                // 后台预取资源，不阻塞启动；冷启动首问就不必等下载
                try await repository.prepareEmbedding()
                return
            }

            debugLog("[QuestionIndex] sync needed, indexed=\(indexedCount), signature=\(signature)")
            debugLog("[QuestionIndex] preparing embedding assets")
            try await repository.prepareEmbedding()
            debugLog("[QuestionIndex] embedding assets ready")

            let start = Date()
            let result = try await repository.synchronizeIndex { done, total in
                if done == total || done % 500 == 0 {
                    debugLog("[QuestionIndex] progress \(done)/\(total)")
                }
            }
            defaults.set(signature, forKey: Self.signatureKey)
            let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
            debugLog("[QuestionIndex] done in \(elapsed)s, indexed=\(result.indexed), skipped=\(result.skipped), rebuilt=\(result.rebuilt)")
        } catch {
            debugLog("[QuestionIndex] failed: \(error)")
        }
    }
}
