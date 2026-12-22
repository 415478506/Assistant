//
//  Models.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/18.
//

import Foundation

nonisolated enum MessageRole: String, Codable, Sendable {
    case system, user, assistant
}

nonisolated enum ChatMessageStatus: String, Codable, Sendable {
    case pending
    case streaming
    case completed
    case paused
    case failed
}

nonisolated struct ChatMessage: Identifiable, Sendable {
    let id = UUID()
    let role: MessageRole
    var content: String
    var status: ChatMessageStatus
    var errorType: String?
    var errorReason: String?
    var citations: [QuestionCitation]

    init(
        role: MessageRole,
        content: String,
        status: ChatMessageStatus = .completed,
        errorType: String? = nil,
        errorReason: String? = nil,
        citations: [QuestionCitation] = []
    ) {
        self.role = role
        self.content = content
        self.status = status
        self.errorType = errorType
        self.errorReason = errorReason
        self.citations = citations
    }
}

/// 引用元数据独立于正文传递，每轮回复保留自己的编号与原题。
nonisolated enum ChatStreamEvent: Sendable {
    case text(String)
    case citations([QuestionCitation])
}

nonisolated struct StreamRequest: Encodable, Sendable {
    let messages: [ChatCompletionMessage]
}

nonisolated struct ChatCompletionMessage: Encodable, Sendable {
    let role: MessageRole
    let content: String
}

nonisolated struct StreamResponse: Decodable {
    let choices: [Choice]
}

nonisolated struct Choice: Decodable {
    let delta: Delta
    let finishReason: String?

    enum CodingKeys: String, CodingKey {
        case delta
        case finishReason = "finish_reason"
    }
}

nonisolated struct Delta: Decodable {
    let content: String?
}

/// 仅重放完整问答；中断或失败的一轮仍保留在界面，不传给模型。
nonisolated enum ConversationHistory {
    static func completedMessages(from messages: [ChatMessage]) -> [ChatCompletionMessage] {
        var result: [ChatCompletionMessage] = []
        var pendingUser: ChatMessage?
        for message in messages {
            switch message.role {
            case .user:
                pendingUser = message.status == .completed && !message.content.isEmpty ? message : nil
            case .assistant:
                if message.status == .completed, !message.content.isEmpty, let user = pendingUser {
                    result.append(.init(role: .user, content: user.content))
                    result.append(.init(role: .assistant, content: message.content))
                }
                pendingUser = nil
            case .system:
                break
            }
        }
        return result
    }
}
