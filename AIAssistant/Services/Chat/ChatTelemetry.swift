import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatTelemetry: Sendable {
    func log(_ message: @autoclosure () -> String)
    func logPrompt(_ request: StreamRequest)
}

/// 日志在 Release 中不输出，消息插值也不求值。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct DebugChatTelemetry: ChatTelemetry {
    func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        debugLog(message())
        #endif
    }

    func logPrompt(_ request: StreamRequest) {
        #if DEBUG
        let total = request.messages.reduce(0) { $0 + $1.content.count }
        debugLog("[Prompt] ----- begin: messages=\(request.messages.count), chars=\(total) -----")
        for (index, message) in request.messages.enumerated() {
            debugLog("[Prompt] #\(index) role=\(message.role.rawValue) chars=\(message.content.count)")
            debugLog(formattedContent(of: message))
        }
        debugLog("[Prompt] ----- end -----")
        #endif
    }

    private func formattedContent(of message: ChatCompletionMessage) -> String {
        let marker = "\n\n请回答本轮问题：\n"
        guard message.role == .user, let range = message.content.range(of: marker) else {
            return message.content
        }
        return """
        [参考资料]
        \(message.content[..<range.lowerBound])

        [本轮问题]
        \(message.content[range.upperBound...])
        """
    }
}
