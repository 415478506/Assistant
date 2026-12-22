import Foundation

/// 把一道题拆成若干语义完整的片段，分别向量化。
/// 旧版把题干、选项、解析、知识点拼成一整段再取 token 质心，
/// 导致短查询与长文本严重不对称、罕见词被平均掉。新版保留题目与查询相近的粒度。
/// 答案不进入文本，避免检索片段直接泄露答案。
nonisolated enum QuestionEmbeddingText {
    /// 模板版本；修改拼接方式时递增，索引会随之重建。
    static let algorithm = "question-chunk-v2"

    static func chunks(from question: Question) -> [String] {
        let header = tags(for: question).map { "【" + $0.joined(separator: " · ") + "】" }
        let ask = cleaned(question.ask)
        let optionLines = question.options.map { "\($0.letter). \($0.text)" }
        let explanation = cleaned(question.explanation)
        let knowledge = question.knowledgeTags

        var chunks: [String] = []
        // 题干单独成段：短查询最容易命中的部分。
        if let ask {
            chunks.append([header, ask].compactMap { $0 }.joined(separator: "\n"))
        }
        // 题干 + 选项：选项本身常常携带关键限定词。
        if !optionLines.isEmpty {
            chunks.append([ask, optionLines.joined(separator: "\n")].compactMap { $0 }.joined(separator: "\n"))
        }
        // 解析与知识点各自成段，用于依据型查询；不与题干混在一起。
        if let explanation {
            chunks.append("解析：" + explanation)
        }
        if !knowledge.isEmpty {
            chunks.append("知识点：" + knowledge.joined(separator: "、"))
        }
        return chunks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 兼容旧调用：返回拼接后的文本，索引构建请使用 `chunks(from:)`。
    static func make(from question: Question) -> String {
        chunks(from: question).joined(separator: "\n")
    }

    private static func tags(for question: Question) -> [String]? {
        let tags = [subjectTitle(of: question), kindTitle(of: question)].compactMap { $0 }
        return tags.isEmpty ? nil : tags
    }

    private static func subjectTitle(of question: Question) -> String? {
        switch question.subject {
        case .one: "科目一"
        case .four: "科目四"
        case nil: nil
        }
    }

    private static func kindTitle(of question: Question) -> String? {
        switch question.kind {
        case .judgment: "判断题"
        case .singleChoice: "单选题"
        case .multipleChoice: "多选题"
        case nil: nil
        }
    }

    private static func cleaned(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
