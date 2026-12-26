import Foundation

/// 用题库检索结果拼出的问答请求。
nonisolated struct QuestionChatPrompt {
    let request: StreamRequest
    /// 回答末尾附带的参考题目，帮助用户回看原题。
    let citations: [QuestionCitation]

    /// 参考资料只是数据；保留原问题，工具触发规则不会读取拼接后的题目正文。
    static func make(request: StreamRequest, matches: [QuestionRepository.Match]) throws -> Self {
        guard let question = request.messages.last, question.role == .user else {
            throw QuestionChatError.invalidRequest
        }

        guard question.content.count <= 2_000 else { throw QuestionChatError.questionTooLong }

        let sourceLimit = 5
        debugLog("[RAG][PromptBuild] begin: matches=\(matches.count), sourceLimit=\(sourceLimit)")
        var remaining = 3_200
        var sources: [[String: Any]] = []
        var labels: [String] = []
        var citations: [QuestionCitation] = []

        for match in matches.prefix(sourceLimit) where remaining > 0 {
            let item = match.question
            // 题干被截断就整道丢弃：半句题干会被模型当成完整陈述去解释。
            guard let rawAsk = item.ask?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawAsk.isEmpty, rawAsk.count <= remaining else {
                continue
            }
            let ask = rawAsk
            remaining -= ask.count
            let explanation = clip(item.explanation, limit: max(remaining, 0))
            remaining -= explanation.count

            let number = sources.count + 1
            // 溯源信息只留模型用得上的：题型决定语气，题干决定它在讲哪道题。
            var original: [String: Any] = [
                "题型": kindTitle(item.kind),
                "题干": ask,
            ]
            if item.kind == .judgment {
                switch item.correctLetters {
                case ["A"]: original["题干判定"] = "正确"
                case ["B"]: original["题干判定"] = "错误"
                default: break
                }
            } else if !item.correctAnswerText.isEmpty {
                // 只给正确项文本，不给四个干扰项：干扰项是现成的错误答案，
                // 小模型容易照着答「选 B」；解析里本来就写了其余项为什么不选。
                original["标准答案"] = item.correctAnswerText
            }

            var source: [String: Any] = [
                "编号": "[\(number)]",
                "题号": String(item.id),
                "科目": subjectTitle(item.subject),
                "原题溯源": original,
            ]
            // 章节是唯一标明地区来源的字段，prompt 里那条地区约束靠它；
            // 全国卷是空串（25%），空就不输出。
            if let section = item.sectionName, !section.isEmpty {
                source["章节"] = section
            }
            if !item.knowledgeTags.isEmpty {
                source["知识点"] = item.knowledgeTags
            }
            if !explanation.isEmpty {
                source["事实依据"] = explanation
            }
            if item.picture?.isEmpty == false {
                source["图片"] = "原题带图，本资料不含图像，不要描述图形"
            }
            sources.append(source)
            let citation = QuestionCitation(number: number, question: item)
            citations.append(citation)

            let subject = subjectTitle(item.subject)
            let subjectLabel = subject.isEmpty ? "科目未标注" : subject
            let label = "\\[\(number)\\] \(subjectLabel) · \(kindTitle(item.kind)) · 查看原题"
            labels.append("[\(label)](\(citation.urlString))")
        }

        guard !sources.isEmpty else {
            throw QuestionChatError.noSources
        }
        let data = try JSONSerialization.data(withJSONObject: sources, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // 原来这里有 6 行 rules，内容与 DrivePrompt.tutor 100% 重复，已合并。
        let systemText = request.messages
            .filter { $0.role == .system }
            .map(\.content)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 调用方没给 system 时用统一文案兜底，避免 RAG 路径裸奔。
        let instructions = ChatCompletionMessage(
            role: .system,
            content: systemText.isEmpty ? DrivePrompt.tutor : systemText
        )
     
        // 一轮完整输入，避免连续 user 消息；不重放旧模型答案，避免把旧拒答当作示例。
        // 结论前置：把 top1 的答案从 JSON 里提到末尾，摆在问题后面。
        // 0.6B 从 5 条资料里「自己找答案」时，最省力的续写就是再抄一遍题干
        // （本轮问题与 source[1] 的题干几乎一字不差，且「爆胎」在上下文里出现十几次）；
        // 这里改成检索定结论、模型只讲原因，把「找答案」这一步从模型手里拿走。
        let firstTrace = sources.first?["原题溯源"] as? [String: Any]
        let conclusion = (firstTrace?["标准答案"] as? String)
            ?? (firstTrace?["题干判定"] as? String)
            ?? ""
        var tail = "\n\n本轮问题：\n" + question.content
        if !conclusion.isEmpty {
            tail += "\n\n题库结论：" + conclusion
        }
        tail += "\n\n请用一两句话解释原因，让考生能记住："

        let input = ChatCompletionMessage(role: .user, content:
            "参考依据（JSON，原题信息仅供溯源）：\n" + String(decoding: data, as: UTF8.self)
            + tail)
        let messages = [instructions, input]
        let promptChars = messages.reduce(0) { $0 + $1.content.count }
        debugLog("[RAG][PromptBuild] ready: sources=\(sources.count), citations=\(citations.count), "
            + "messages=\(messages.count), chars=\(promptChars), conclusionChars=\(conclusion.count)")
      
        guard promptChars <= 6_000 else {
            debugLog("[RAG][PromptBuild] failed: exceeds 6000 chars")
            throw QuestionChatError.questionTooLong
        }
        return Self(request: StreamRequest(messages: messages),
                    citations: citations)
    }

    private static func clip(_ text: String?, limit: Int) -> String {
        guard limit > 0, let text else { return "" }
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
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
}

nonisolated enum QuestionChatError: LocalizedError {
    case noSources
    case questionTooLong
    case invalidRequest

    var errorDescription: String? {
        switch self {
        case .noSources: "题库中没有找到可用的参考题目"
        case .questionTooLong: "当前问题过长，无法同时放入参考题目，请缩短问题后重试"
        case .invalidRequest: "题库问答请求必须以用户问题结尾"
        }
    }
}
