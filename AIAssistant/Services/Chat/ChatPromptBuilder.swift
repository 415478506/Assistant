import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatPromptBuilding: Sendable {
    func ordinaryRequest(for request: StreamRequest) -> StreamRequest
    func groundedPrompt(for request: StreamRequest, retrieval: QuestionRetrieval) throws -> QuestionChatPrompt
}

/// 普通会话整理与题库提示词拼装集中在这里。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ChatPromptBuilder: ChatPromptBuilding {
    func ordinaryRequest(for request: StreamRequest) -> StreamRequest {
        ChatRequestPolicy.modelRequest(for: request)
    }

    func groundedPrompt(for request: StreamRequest, retrieval: QuestionRetrieval) throws -> QuestionChatPrompt {
        try QuestionChatPrompt.make(
            request: replacingLastQuestion(in: request, with: retrieval.query),
            matches: retrieval.matches
        )
    }

    /// 检索改写后的追问也要交给模型，原始聊天记录由 UI 保留。
    private func replacingLastQuestion(in request: StreamRequest, with query: String) -> StreamRequest {
        guard let last = request.messages.last,
              last.role == .user,
              last.content != query else { return request }
        var messages = request.messages
        messages[messages.count - 1] = ChatCompletionMessage(role: .user, content: query)
        return StreamRequest(messages: messages)
    }
}
