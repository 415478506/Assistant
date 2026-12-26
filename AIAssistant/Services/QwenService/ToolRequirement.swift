import FoundationModels
import Foundation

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

    /// 工具判定只看用户原话。
    ///
    /// 题库路径的 prompt 形如「参考依据（JSON…）\n\n本轮问题：\n用户原话」，
    /// JSON 里的「题型」「题干」「题号」这些键名本身带业务字眼，
    /// 全文匹配会让每个带资料的提问都被判成要调工具。所以先切出最后那句。
    static func userFacingQuestion(_ prompt: String) -> String {
        let marker = "本轮问题："
        guard let range = prompt.range(of: marker, options: .backwards) else {
            return prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prompt[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
