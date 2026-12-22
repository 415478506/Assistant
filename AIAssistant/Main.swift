import SwiftUI

@main struct Main: App {
    // 聊天视图状态在 App 生命周期内复用，切换场景不会丢失会话。
    @StateObject private var vm = AssistantVM()
    // 启动任务各自独立：模型预热与题目向量索引互不阻塞，失败也不影响界面。
    private let questionIndex = QuestionIndexCoordinator()
    private let modelPrewarm = QwenPrewarmCoordinator()

    var body: some Scene {
        WindowGroup {
            AssistantView(vm: vm)
                // 后台加载本地模型，首次需要为 Neural Engine 特化编译。
                .task {
                    await modelPrewarm.start()
                }
                // 题库指纹未变化时直接返回；有变化才下载模型资源并同步向量索引。
                .task {
                    await questionIndex.start()
                }
        }
    }
}
