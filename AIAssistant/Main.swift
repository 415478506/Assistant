import Foundation
import SwiftUI

@main struct Main: App {
    // 聊天视图状态在 App 生命周期内复用，切换场景不会丢失会话。
    @StateObject private var vm = AssistantVM()
    // 启动只做题库索引；Qwen 预热延后到首屏后，避免拖慢首次启动。
    private let questionIndex = QuestionIndexCoordinator()
    private let modelPrewarm = QwenPrewarmCoordinator()

    var body: some Scene {
        WindowGroup {
            AssistantView(vm: vm)
                // 题库指纹未变化时直接返回；有变化才下载模型资源并同步向量索引。
                .task {
                    let start = ContinuousClock.now
                    await questionIndex.start()
                    let seconds = start.duration(to: .now).components.seconds
                    debugLog("[Startup] questionIndex finished, elapsed=\(seconds)s")
                    modelPrewarm.startDeferred()
       
//                    await RecallRankingProbe.run()
                    
                }
        }
    }
}
