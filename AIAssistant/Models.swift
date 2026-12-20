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

    init(
        role: MessageRole,
        content: String,
        status: ChatMessageStatus = .completed,
        errorType: String? = nil,
        errorReason: String? = nil
    ) {
        self.role = role
        self.content = content
        self.status = status
        self.errorType = errorType
        self.errorReason = errorReason
    }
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
