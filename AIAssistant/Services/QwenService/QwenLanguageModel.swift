import Foundation
import FoundationModels

/// 为未实现 required 模式的 CoreAI provider 补齐工具协议。
/// 模型生成工具选择和参数；此适配器只发出 toolCalls 事件，不执行业务函数。
@available(iOS 27.0, macOS 27.0, *)
struct QwenLanguageModel<Base: LanguageModel>: LanguageModel {
    let base: Base
    var capabilities: LanguageModelCapabilities { base.capabilities }
    var executorConfiguration: Executor.Configuration { .init(base: base.executorConfiguration) }

    struct Executor: LanguageModelExecutor {
        typealias Model = QwenLanguageModel<Base>
        struct Configuration: Hashable, Sendable { let base: Base.Executor.Configuration }
        let delegate: Base.Executor
        init(configuration: Configuration) throws { delegate = try Base.Executor(configuration: configuration.base) }
        func prewarm(model: Model, transcript: Transcript) { delegate.prewarm(model: model.base, transcript: transcript) }

        nonisolated(nonsending) func respond(
            to request: LanguageModelExecutorGenerationRequest, model: Model,
            streamingInto channel: LanguageModelExecutorGenerationChannel
        ) async throws {
            guard request.generationOptions.toolCallingMode == .required else {
                try await delegate.respond(to: request, model: model.base, streamingInto: channel)
                return
            }
            guard !request.enabledToolDefinitions.isEmpty else { throw AdapterError.noTools }
            let schema = try Self.callSchema(tools: request.enabledToolDefinitions)
            var entries = Array(request.transcript)
            entries = entries.map { entry in
                if case .instructions(var value) = entry {
                    value.toolDefinitions = []
                    value.segments.append(.text(.init(content: "本轮必须选择一个工具并根据用户问题生成参数，不能直接回答。")))
                    return .instructions(value)
                }
                return entry
            }
            let selector = LanguageModelSession(model: model.base, tools: [], transcript: Transcript(entries: entries))
            let toolDescriptions = request.enabledToolDefinitions.map { "\($0.name)：\($0.description)" }.joined(separator: "\n")
            let selection = try await selector.respond(
                to: "根据最后一个用户问题，从以下工具选择一个，依据工具说明生成符合 schema 的参数。\n" + toolDescriptions,
                schema: schema,
                options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 512, toolCallingMode: .disallowed),
                // 工具参数选择也沿用外层的思考模式，避免 Qwen3 在 JSON 前生成思考内容。
                contextOptions: ContextOptions(includeSchemaInPrompt: true,
                    reasoningLevel: request.contextOptions.reasoningLevel)
            )
            try Task.checkCancellation()
            let name = try selection.content.value(String.self, forProperty: "name")
            guard request.enabledToolDefinitions.contains(where: { $0.name == name }) else { throw AdapterError.noTools }
            let arguments = try selection.content.value(GeneratedContent.self, forProperty: "arguments")
            await channel.send(.toolCalls(action: .toolCall(
                id: UUID().uuidString, name: name,
                action: .appendArguments(arguments.jsonString, tokenCount: 1)
            )))
        }

        static func callSchema(tools: [Transcript.ToolDefinition]) throws -> GenerationSchema {
            guard !tools.isEmpty else { throw AdapterError.noTools }
            let alternatives: [[String: Any]] = try tools.map { tool in
                guard var parameters = try JSONSerialization.jsonObject(
                    with: JSONEncoder().encode(tool.parameters)) as? [String: Any] else {
                    throw AdapterError.invalidParameters(tool.name)
                }
                // 各工具的 Arguments 可能同名；独立命名，避免 SDK 合并成同一参数类型。
                parameters["title"] = "ToolArguments_\(tool.name)"
                return ["title": "ToolCall_\(tool.name)", "type": "object", "properties": [
                    "name": ["type": "string", "enum": [tool.name]], "arguments": parameters
                ], "required": ["name", "arguments"], "additionalProperties": false]
            }
            // Foundation Models 要求 anyOf Schema 具有 title；缺少时会抛出解码错误 4864。
            let schema: [String: Any] = alternatives.count == 1
                ? alternatives[0]
                : ["title": "ToolCall", "anyOf": alternatives]
            return try JSONDecoder().decode(GenerationSchema.self, from: JSONSerialization.data(withJSONObject: schema))
        }
        enum AdapterError: Error {
            case noTools
            case invalidParameters(String)
        }
    }
}
