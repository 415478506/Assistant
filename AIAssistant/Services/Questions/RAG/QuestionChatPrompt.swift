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
            // 题干不进 prompt。它就是「本轮问题」本身（浙江那轮向量距离 0.0000，一字不差），
            // 摆进资料只会被模型抄成开头或结尾。判断题的题干更是反向诱饵：
            // 它是「待判断的说法」，与用户疑问句同形，实测让模型照着答成了相反方向。
            // 题干由 citations 卡片单独展示给用户。
            let explanation = clip(item.explanation, limit: max(remaining, 1))
            remaining -= explanation.count

            let number = sources.count + 1
            // 字段一律用平铺的自然词，不再套「原题溯源」这一层：
            // 嵌套结构里的 key 名会被模型当成引用标签抄进正文
            // （实测输出「依据《浙江省…办法》（原题溯源：事实依据）」）。
            var source: [String: Any] = [
                "编号": "[\(number)]",
                "题号": String(item.id),
                "科目": subjectTitle(item.subject),
                "题型": kindTitle(item.kind),
            ]
            if item.kind == .judgment {
                // 判断题的答案就是「正确／错误」，直接写进结论位。
                switch item.correctLetters {
                case ["A"]:
                    source["判定"] = "正确"
                case ["B"]:
                    source["判定"] = "错误"
                default:
                    break
                }
            } else if !item.correctAnswerText.isEmpty {
                // 只给正确项文本，不给四个干扰项：干扰项是现成的错误答案，
                // 小模型容易照着答「选 B」；解析里本来就写了其余项为什么不选。
                source["答案"] = item.correctAnswerText
            }
            // 章节是唯一标明地区来源的字段，prompt 里那条地区约束靠它；
            // 全国卷是空串（25%），空就不输出。
            if let section = item.sectionName, !section.isEmpty {
                source["章节"] = section
            }
            if !item.knowledgeTags.isEmpty {
                source["知识点"] = item.knowledgeTags
            }
            if !explanation.isEmpty {
                source["原文"] = explanation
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
        // 0.6B 从 5 条资料里「自己找答案」时，最省力的续写就是再抄一遍上下文；
        // 这里改成检索定结论、模型只讲原因，把「找答案」这一步从模型手里拿走。
        let first = sources.first
        var conclusion = (first?["答案"] as? String) ?? ""
        if let verdict = first?["判定"] as? String {
            // 判断题的判定是判词，不是可抄的答案。
            // 只给「错误」时模型得做否定推理（实测答反：结论=错误 却答「可以上高速」）；
            // 只给一句指令时模型没有起手内容，就把最近的「本轮问题」抄下来当开头
            // （实测以「河南省摩托车排量大可以上高速吗？」起头，然后才说错误）。
            // 原文本身就是正确说法，取它的规定分句当结论，给模型一句能直接抄的话。
            if verdict == "错误", let provision = provisionTail(first?["原文"] as? String) {
                conclusion = "该说法错误：\(provision)"
            } else {
                conclusion = verdict == "错误" ? "该说法错误" : "该说法正确"
            }
        }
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

    /// 判断题的原文多是「主体列举，规定动作」的长条文，规定落在最后一个分句上。
    /// 「…摩托车、三轮机动车…的机动车，不得进入高速公路。」→「不得进入高速公路」。
    /// 末分句没有情态词（比如只是名词结尾）就返回 nil，退回判词，避免抄出半句。
    private static func provisionTail(_ text: String?) -> String? {
        guard let text else { return nil }
        let parts = text.split(whereSeparator: { "，。；,;".contains($0) })
        guard let last = parts.last?.trimmingCharacters(in: .whitespacesAndNewlines),
              !last.isEmpty, last.count <= 40 else { return nil }
        let markers = ["不得", "禁止", "应当", "必须", "可以", "不能", "不允许"]
        guard markers.contains(where: { last.contains($0) }) else { return nil }
        return last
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
