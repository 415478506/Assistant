import FoundationModels
import Foundation

/// 声明当前问题必需的工具；工具参数和最终回答仍由模型生成。
///
/// `Output == String` 不是审美选择：`Tool.call(arguments:)` 返回的是关联类型 `Output`，
/// 不约束它就无法在协议扩展里把结果当字符串交回调用方。
/// 本工程的工具都是「查完直接给一段中文」，所以这一层统一收敛成 String。
@available(iOS 27.0, macOS 27.0, *)
protocol ToolInvocationPolicy: Tool where Output == String {
    nonisolated func requiresInvocation(for prompt: String) -> Bool

    /// 用模型产出的 JSON 参数执行工具（默认实现见下方扩展）。
    ///
    /// 声明成协议要求而不是纯扩展方法：`ServerManager` 手里是 `any ToolInvocationPolicy`，
    /// 只有走协议目击表的方法才能在存在类型上直接调用。
    func call(argumentsJSON: String) async throws -> String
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

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ToolSelectionError: Error {
    /// 候选集为空却要求选一个。
    case noTools
    /// 工具的 `parameters` 不是合法 JSON 对象，拼不出 schema。
    case invalidParameters(String)
    /// 模型给出的工具名不在候选集里。
    case unknownTool(String)
}

@available(iOS 27.0, macOS 27.0, *)
extension ToolInvocationPolicy {
    /// 用模型产出的 JSON 参数执行工具。
    ///
    /// 参数解不出来属于业务失败：给一句能照着改的说法，不把解码错误抛给用户。
    /// 工具轮由代码驱动（见 `QwenService.selectTool`），所以这里是唯一执行入口。
    func call(argumentsJSON: String) async throws -> String {
        guard let content = try? GeneratedContent(json: argumentsJSON),
              let arguments = try? Self.Arguments(content) else {
            return "这次没取到可用的检索条件，换个问法再试；也可以直接报题号。"
        }
        return try await call(arguments: arguments)
    }
}
