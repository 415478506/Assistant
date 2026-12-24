//
//  QueryComposer.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/23.
//

import Foundation

/// 追问改写：把指代性短句补成自足的问句，供检索与生成共用。
/// 只改查询文本，不改题库、不重建索引、不重放历史（避免旧答案污染与 token 膨胀）。
nonisolated enum QueryComposer {
    /// 承接上一轮的信号词。刻意不收「这个 / 那个」：
    /// 题库里「这个标志是何含义」本身就是完整题干，收了会被误判成追问。
    private static let pronouns = [
        "那", "还有", "它", "上面", "刚才", "前面", "这种", "这类", "呢",
    ]

    /// 超过这个长度一般认为自带完整语义，不再拼接。
    static let maxFollowUpLength = 12

    /// 句首命中这些时按完整问题处理，避免标志题被拼上无关上文。
    private static let standalonePrefixes = ["那个标志", "这个标志", "哪个标志"]

    /// - Parameters:
    ///   - history: 之前的用户提问，按时间正序。
    ///   - current: 本轮原始输入。
    /// - Returns: 追问时返回「最近一条自足提问 + 本轮」，否则原样返回。
    static func compose(history: [String], current: String) -> String {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFollowUpLength else { return trimmed }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return trimmed }
        guard pronouns.contains(where: { trimmed.contains($0) }) else { return trimmed }
        // 跨过中间的追问，回找最近一条能独立成立的提问作锚点。
        guard let anchor = history.last(where: isSelfContained) else { return trimmed }
        // 锚点已经包含本次输入（重复发送）时不再拼接。
        guard !anchor.contains(trimmed) else { return anchor }
        return anchor + " " + trimmed
    }

    /// 一句话能否独立成立：够长、或不含承接信号词。
    private static func isSelfContained(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard trimmed.count <= maxFollowUpLength else { return true }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return true }
        return !pronouns.contains(where: { trimmed.contains($0) })
    }
    
/// 看起来是追问、但历史里找不到锚点：此时不该检索。
    static func hasUnresolvedReference(history: [String], current: String) -> Bool {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFollowUpLength else { return false }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return false }
        guard pronouns.contains(where: { trimmed.contains($0) }) else { return false }
        return !history.contains(where: isSelfContained)
    }
}

