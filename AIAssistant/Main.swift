import SwiftUI

@main struct Main: App {
    // App 生命周期内复用同一套服务，启动预热与聊天共享模型。
    @StateObject private var vm = AssistantVM()

    var body: some Scene {
        WindowGroup {
            AssistantView(vm: vm)
                .task {
                    await vm.prepareModel()
                }
        }
    }
}
