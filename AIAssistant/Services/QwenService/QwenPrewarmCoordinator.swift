import Foundation

/// 延迟预热本地模型：不占用首次启动的磁盘 IO 与 Neural Engine，首屏稳定后再后台加载。
/// 只执行一次，失败不阻断聊天，后续请求会自动重试加载。
@available(iOS 27.0, macOS 27.0, *)
@MainActor
final class QwenPrewarmCoordinator {

    private var isRunning = false

    /// 启动后延迟在后台预热，避免与首次题库同步争抢资源、拖慢首屏。
    func startDeferred() {
        guard !isRunning else { return }
        isRunning = true
        Task.detached(priority: .utility) {
        
            let start = ContinuousClock.now
            print("[QwenPrewarm] deferred start")
            await QwenService.shared.prewarm()
            let seconds = start.duration(to: .now).components.seconds
            print("[QwenPrewarm] finished, elapsed=\(seconds)s")
        }
    }

    /// 立即预热，供需要同步等待模型就绪的场景使用。
    func start() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        await QwenService.shared.prewarm()
    }
}
