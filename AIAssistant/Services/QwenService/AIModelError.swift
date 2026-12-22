import Foundation

nonisolated enum AIModelError: LocalizedError, Equatable {
    case notAvailable
    case modelResourceMissing
    case taskCancelled
    case nonIncrementalResponse
    case repetitiveResponse
    case invalidMessages
    case toolCallingUnavailable
    var errorDescription: String? {
        switch self {
        case .notAvailable: return "系统模型不可用"
        case .modelResourceMissing: return "未找到 Qwen 模型资源"
        case .taskCancelled: return "任务已取消"
        case .nonIncrementalResponse: return "模型返回的文本无法追加"
        case .repetitiveResponse: return "检测到模型连续重复生成，已停止，请重试"
        case .invalidMessages: return "消息列表必须以用户消息结尾"
        case .toolCallingUnavailable: return "当前模型或 tokenizer 未识别出工具调用格式"
        }
    }
}
