import FoundationModels

/// 可选策略：仅声明什么问题必须查工具，参数和最终回答仍由模型生成。
@available(iOS 27.0, macOS 27.0, *)
protocol ToolInvocationPolicy: Tool {
    nonisolated func requiresInvocation(for prompt: String) -> Bool
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ToolRequirement {
    static func requiresTool(for prompt: String, tools: [any Tool]) -> Bool {
        tools.contains { tool in
            (tool as? any ToolInvocationPolicy)?.requiresInvocation(for: prompt) == true
        }
    }
}
