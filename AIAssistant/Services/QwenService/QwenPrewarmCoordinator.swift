import Foundation

/// 启动时预热本地模型：只执行一次，失败不阻断聊天，后续请求会自动重试加载。
@available(iOS 27.0, macOS 27.0, *)
@MainActor
final class QwenPrewarmCoordinator {
    private var isRunning = false

    func start() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        await QwenService.shared.prewarm()
    }
}
