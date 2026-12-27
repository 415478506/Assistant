import Foundation
import FoundationModels

/// 工具调用参数的 JSON Schema。
///
/// 单工具时就是那一个分支；多工具时用 `anyOf` 并列，模型在受约束解码下只能选其中之一。
/// Foundation Models 要求 anyOf 的每个分支都带 `title`，缺了会以解码错误 4864 抛出。
///
/// 参数结构仍来自 `@Generable Arguments`（经 `Tool.parameters`），所以 `@Guide` 在这里
/// 是硬约束、不是 prompt 里的软建议 —— 这是模型能把 `region` 一次填对的真正原因。
@available(iOS 27.0, macOS 27.0, *)
nonisolated enum QwenToolCallSchema {
    static func make(tools: [any Tool]) throws -> GenerationSchema {
        guard !tools.isEmpty else { throw ToolSelectionError.noTools }
        let alternatives: [[String: Any]] = try tools.map { tool in
            guard var parameters = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(tool.parameters)) as? [String: Any] else {
                throw ToolSelectionError.invalidParameters(tool.name)
            }
            // 各工具的 Arguments 可能同名；独立命名，避免 SDK 合并成同一参数类型。
            parameters["title"] = "ToolArguments_\(tool.name)"
            return ["title": "ToolCall_\(tool.name)", "type": "object", "properties": [
                "name": ["type": "string", "enum": [tool.name]], "arguments": parameters
            ], "required": ["name", "arguments"], "additionalProperties": false]
        }
        let schema: [String: Any] = alternatives.count == 1
            ? alternatives[0]
            : ["title": "ToolCall", "anyOf": alternatives]
        return try JSONDecoder().decode(GenerationSchema.self, from: JSONSerialization.data(withJSONObject: schema))
    }
}
