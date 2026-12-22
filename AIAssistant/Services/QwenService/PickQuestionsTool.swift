import Foundation
import FoundationModels

/// 从本地题库随机抽题，供模型在用户明确要求练习时调用。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct PickQuestionsTool: Tool {
    let name = "pick_questions"
    let description = "从本地驾考题库随机抽取题目供练习。用户要求来几道题、出题练习或刷题时调用。"

    @Generable
    struct Arguments {
        @Guide(description: "题目数量，用阿拉伯数字 1 到 5；用户没有说明时填空字符串")
        var count: String

        @Guide(description: "科目一的编号是 1，科目四是 4；用户没有指定时填空字符串")
        var subject: String
    }

    func call(arguments: Arguments) async throws -> String {
        try Task.checkCancellation()
        let count = Self.parseCount(arguments.count)
        let subject = Self.parseSubject(arguments.subject)
        print("[Tool] pick_questions started: count=\(count), subject=\(arguments.subject)")

        let repository = try await MainActor.run { try QuestionRepository.shared() }
        let questions = try repository.randomQuestions(count: count, subject: subject)
        guard !questions.isEmpty else { return "题库中没有符合条件的题目" }

        let entries: [[String: Any]] = questions.map { question in
            [
                "题目ID": String(question.id),
                "科目": subjectTitle(question.subject),
                "章节": question.sectionName ?? "",
                "题型": kindTitle(question.kind),
                "题干": question.ask ?? "",
                "选项": question.options.map { "\($0.letter). \($0.text)" },
                "答案": question.correctAnswerText,
                "解析": question.explanation ?? "",
                "知识点": question.knowledgeTags,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: entries,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print("[Tool] pick_questions completed: \(questions.count) questions")
        return String(decoding: data, as: UTF8.self)
    }

    private func subjectTitle(_ subject: Question.Subject?) -> String {
        switch subject {
        case .one: "科目一"
        case .four: "科目四"
        case nil: ""
        }
    }

    /// 模型可能返回数字、中文数字或直接留空，统一兜底为 3 道。
    private static func parseCount(_ text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(trimmed) { return min(max(value, 1), 5) }
        let chinese: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5]
        for (character, value) in chinese where trimmed.contains(character) {
            return value
        }
        return 3
    }

    private static func parseSubject(_ text: String) -> Question.Subject? {
        if text.contains("四") || text.contains("4") { return .four }
        if text.contains("一") || text.contains("1") { return .one }
        return nil
    }

    private func kindTitle(_ kind: Question.Kind?) -> String {
        switch kind {
        case .judgment: "判断题"
        case .singleChoice: "单选题"
        case .multipleChoice: "多选题"
        case nil: "题目"
        }
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension PickQuestionsTool: ToolInvocationPolicy {
    /// 只要是「要题练习」而不是「求解某道题」，就强制走本地工具。
    nonisolated func requiresInvocation(for prompt: String) -> Bool {
        let text = prompt.filter { !$0.isWhitespace }
        guard text.contains("题") else { return false }
        let solvingCues = ["这道", "这题", "怎么选", "选什么", "为什么", "解析", "答案", "对错", "判断对", "讲讲这"]
        return !solvingCues.contains { text.contains($0) }
    }
}
