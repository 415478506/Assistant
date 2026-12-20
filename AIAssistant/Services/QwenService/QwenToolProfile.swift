import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum QwenToolCallCountKey: SessionPropertyKey {
    static var defaultValue: Int { 0 }
}

@available(iOS 27.0, macOS 27.0, *)
extension SessionPropertyValues {
    nonisolated var qwenToolCallCount: Int {
        get { self[QwenToolCallCountKey.self] }
        set { self[QwenToolCallCountKey.self] = newValue }
    }
}

/// 首个工具调用前 required，之后 allowed，让模型根据结果回答。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct QwenToolProfile<M: LanguageModel>: LanguageModelSession.DynamicProfile, Sendable {
    let model: M
    let tools: [any Tool]
    let instructions: String
    let requiresTool: Bool
    // 显式使用 SessionProperty 的存储，避免包装器的可变后备属性被默认隔离到 MainActor。
    private let toolCallCount: LanguageModelSession.SessionProperty<Int>

    init(model: M, tools: [any Tool], instructions: String, requiresTool: Bool) {
        self.model = model
        self.tools = tools
        self.instructions = instructions
        self.requiresTool = requiresTool
        self.toolCallCount = .init(\.qwenToolCallCount)
    }

    var body: some LanguageModelSession.DynamicProfile {
        Profile {
            Instructions(instructions)
            tools
        }
        .model(model)
        .toolCallingMode(requiresTool && toolCallCount.wrappedValue == 0 ? .required : .allowed)
        .onToolCall {
            guard toolCallCount.wrappedValue < 3 else { throw ToolFlowError.tooManyCalls }
            toolCallCount.wrappedValue += 1
        }
    }
    enum ToolFlowError: Error { case tooManyCalls }
}
