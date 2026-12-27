import FoundationModels

/// 会话配置：模型 + 指令 + 关掉 Qwen3 的思考。
///
/// 工具已经不进会话了：工具轮由 `QwenService.selectTool` 只产出参数，
/// 工具执行和正文都在代码里。所以这里不再有 toolCallingMode 的三态
/// （required → allowed → disallowed）和调用计数上限 —— 那是「框架替我们跑工具循环」
/// 才需要的状态机，循环取消后一并删掉。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct QwenToolProfile<M: LanguageModel>: LanguageModelSession.DynamicProfile, Sendable {
    let model: M
    let instructions: String

    init(model: M, instructions: String) {
        self.model = model
        self.instructions = instructions
    }

    var body: some LanguageModelSession.DynamicProfile {
        Profile {
            Instructions(instructions)
        }
        .model(model)
        // Qwen3 默认允许思考。nil（包括 Optional.none）不会关闭它；
        // CoreAI 将 custom("none") 映射为模板参数 enable_thinking=false。
        .reasoningLevel(model.capabilities.contains(.reasoning) ? .custom("none") : nil)
    }
}
