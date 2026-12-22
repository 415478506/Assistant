import FoundationModels

/// 声明当前问题必需的工具；工具参数和最终回答仍由模型生成。
@available(iOS 27.0, macOS 27.0, *)
protocol ToolInvocationPolicy: Tool {
    nonisolated func requiresInvocation(for prompt: String) -> Bool
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ToolRequirement {
    /// 返回匹配当前请求的必需工具，用作本轮候选集。
    /// 无匹配时返回空数组，由调用方保留普通问答的工具策略。
    static func requiredTools(for prompt: String, tools: [any Tool]) -> [any Tool] {
        tools.filter { tool in
            (tool as? any ToolInvocationPolicy)?.requiresInvocation(for: prompt) == true
        }
    }

    static func requiresTool(for prompt: String, tools: [any Tool]) -> Bool {
        !requiredTools(for: prompt, tools: tools).isEmpty
    }
}
