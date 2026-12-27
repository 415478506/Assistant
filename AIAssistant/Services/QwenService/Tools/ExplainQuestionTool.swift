import Foundation
import FoundationModels

/// 按题号读取单道题的完整信息，供用户追问某一道题时使用。
///
/// 为什么需要它：答疑时回答里给的是引用编号 `[1] [2]`，用户下一句往往是
/// 「第 2 道详细讲讲」。这句话没有地区也没有知识主题，走向量检索只能靠猜，
/// 猜中哪一条全看最近邻排序。按题号直查是确定性的。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ExplainQuestionTool {
   
    private static let database: QuestionDatabase? = try? QuestionDatabase.bundled()

    let citations: [QuestionCitation]
    
    /// 题号查询的答案完全确定：题型、题干、答案、解析都在库里，没有需要模型生成的成分。
    /// 直接从用户原话抽题号并查库，绕开模型——0.6B 转述题库原文会套
    /// 「结论：正确 / 理由：…」的判断题模板，还会编造引用编号。
    static func directAnswer(for query: String) async throws -> String? {
        guard let id = extractID(from: query), id >= 1_000 else { return nil }
        guard let database else { return nil }
        guard let question = try database.question(id: id) else { return nil }
        debugLog("[Tool] get_question direct: id=\(id)")
        return render(question)
    }

    /// 从原话里抽题号。只认四到七位连续数字：「题号 1257」「第1257题」「1257」。
    /// 「第 1 题」这种没有四位数字的返回 nil，仍然交给模型去解释「1 不是题号」。
    private static func extractID(from text: String) -> Int64? {
        guard let range = text.range(of: "[0-9]{4,7}", options: .regularExpression) else { return nil }
        return Int64(text[range])
    }

    /// 渲染成给人读的文本。第一句先说题型——用户问「这道题是什么题」，
    /// 第一个要给的信息是题型，不是对错。
    private static func render(_ question: Question) -> String {
        var blocks: [String] = []
        var headline = "这是\(kindTitle(question.kind))"
        let subject = subjectTitle(question.subject)
        if !subject.isEmpty { headline += "，\(subject)" }
        blocks.append(headline + "。")
        blocks.append("题干：" + (question.ask ?? ""))
        // 判断题的 A/B 就是「正确／错误」，列出来没有信息量；单选多选才展开。
        if question.kind != .judgment, !question.options.isEmpty {
            // 一行一个选项：四个选项挤在一段里，手机上要来回找。
            blocks.append(question.options.map { "\($0.letter). \($0.text)" }.joined(separator: "  \n"))
        }
        blocks.append("标准答案：" + question.correctAnswerText)
        if let explanation = question.explanation, !explanation.isEmpty {
            blocks.append("解析：" + explanation)
        }
        if !question.knowledgeTags.isEmpty {
            blocks.append("知识点：" + question.knowledgeTags.joined(separator: "、"))
        }
        // 气泡是 MarkdownUI 渲染的，单个 \n 会被折叠成空格，必须用空行分段。
        return blocks.joined(separator: "\n\n")
    }

    private static func subjectTitle(_ subject: Question.Subject?) -> String {
        switch subject {
        case .one: "科目一"
        case .four: "科目四"
        case nil: ""
        }
    }

    private static func kindTitle(_ kind: Question.Kind?) -> String {
        switch kind {
        case .judgment: "判断题"
        case .singleChoice: "单选题"
        case .multipleChoice: "多选题"
        case nil: "题目"
        }
    }
    
    func answer(for prompt: String) async -> String? {
        
        ChatTelemetry.shared.log("[RAG][explain_question] begin")
        
        if self.requiresInvocation(for: prompt) {
            if let id = await self.citedQuestionID(for: prompt),
               let answer = try? await ExplainQuestionTool.directAnswer(for: "题号 \(id)") {
                ChatTelemetry.shared.log("[RAG][explain_question] explain: answer id=\(id)")
                return answer
            }
            if let answer = try? await ExplainQuestionTool.directAnswer(for: prompt) {
                ChatTelemetry.shared.log("[RAG][explain_question] explain: answer")
                return answer
            }
        }
        
        ChatTelemetry.shared.log("[RAG][explain_question] off")
        return nil
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension ExplainQuestionTool {
    
    /// 只在用户明确点名某一道题时触发。
    /// 落空不主动兜底：普通答疑仍然走向量检索，工具只负责「第几道」和「题号」这两种确定性请求。
    nonisolated func requiresInvocation(for prompt: String) -> Bool {
        let text = prompt
        guard !text.isEmpty else { return false }
        // 「第2道」「第2题」「第3条」「第十题」。range(of:) 默认是字面量搜索，
        // 不显式给 .regularExpression 的话这段正则永远匹配不到——
        // 「第 1 题是什么」会一路落空，工具一次都不会被调用。
        if text.range(of: "第[0-9一二三四五六七八九十]+[道题条]", options: .regularExpression) != nil {
            return true
        }
        // 「题号 329724」「这道题的题号」
        if text.contains("题号") { return true }
        // 用户自己报出的六位题号；同样必须显式 .regularExpression
        if text.range(of: "[0-9]{6}", options: .regularExpression) != nil { return true }
        return false
    }
    
    /// 「解释第一题」「题目二讲一下」「引用 3」→ 上一条回答里第 N 条引用的真实题号。
    /// 这类问句里的「第一题」不是题库题号，而是上文 [1]，所以只在上轮引用里找。
    private func citedQuestionID(for query: String) -> Int64? {
        // 必须先有「题 / 道 / 引用」这类词，否则「第一次开车」会被当成引用 1。
        guard query.contains("题") || query.contains("道") || query.contains("引用") else { return nil }
        let chinese: [Character: Int] = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5]
        let text = query.replacingOccurrences(of: " ", with: "")
        for marker in ["题目", "第", "引用"] {
            guard let range = text.range(of: marker),
                  let first = text[range.upperBound...].first else { continue }
            guard let index = chinese[first] ?? first.wholeNumberValue,
                  (1...5).contains(index),
                  citations.indices.contains(index - 1) else { continue }
            return citations[index - 1].question.id
        }
        return nil
    }
}
