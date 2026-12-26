//
//  SearchQuestionsTool.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/26.
//

import Foundation
import FoundationModels


// MARK: - 条件找题：唯一一个由模型决定调用、并由模型填参数的工具

/// 按条件在题库里找题：用户不报题号，只报主题、地区、科目。
///
/// 为什么只有它算 Function Calling：工具名和参数值都只能由模型从自然语言里得出。
/// 工程里另外两处都绕开了模型，因为它们可以写成规则：
/// - 题库统计：题量是 SQL 聚合，代码算完直接吐数；
/// - `get_question`：题号是四位以上连续数字，代码正则抽号直接查库，不做转述。
/// 「河南卷里摩托车能不能上高速，是哪道题」这句话里没有任何一层能用 if 拆出
/// keywords / region / subject —— 模型读完句子自己填，代码只负责执行。
///
/// 模型产出参数 → 代码按参数查库 → 把查到的题交回模型转述，这条闭环就是
/// 面试时「哪里用了 Function Calling」的那个实例。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct SearchQuestionsTool: ToolInvocationPolicy {
    let name = "search_questions"
    let description = """
    按考点、地区、科目在驾考题库里找题。用户没有报题号、而是用条件找题时调用：\
    「帮我找几道关于爆胎的题」「科一里超速的有哪些」「河南卷里摩托车能不能上高速，是哪道题」。
    keywords 只填考点本身（如「爆胎」「摩托车 上高速」）；地区填 region，科目填 subject，\
    不要把「河南卷」「科目一」「的题」写进 keywords。
    """

    /// 本轮用户原话。工具只拿得到模型填的参数，参数填错时没有第二份参照，
    /// 校验和兜底都需要拿原话比对。由 `ServerManager` 在工具轮次写入（唯一写入点）。
    nonisolated(unsafe) static var currentQuestion = ""

    @Generable
    struct Arguments {
        @Guide(description: """
        从用户原话里摘出的考点词，只写考点本身，不要把地区、科目、「的题」放进来。\
        例：问「帮我找几道关于爆胎的题」填「爆胎」；问「河南卷里摩托车能不能上高速」填「摩托车 上高速」。
        """)
        var keywords: String

        @Guide(description: "只填用户提到的地区名本身，如「河南」「江苏」「南京」。没提就留空；不要把题目内容填到这里。")
        var region: String?

        @Guide(description: "只填「科目一」或「科目四」。没提就留空；不要把题目内容填到这里。")
        var subject: String?

        @Guide(description: "用户要几道题。说「几道」时填 3，「有哪些」填 5，明确说了数量照填。")
        var count: Int?
    }

    /// 和 RAG 进 prompt 的条数一致：再多，0.6B 也只会念前两条。
    private static let maxCount = 5

    func call(arguments: Arguments) async throws -> String {
        let rawKeywords = arguments.keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRegion = arguments.region?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawSubject = arguments.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = min(max(arguments.count ?? 3, 1), Self.maxCount)
        let original = Self.currentQuestion

        // 这一行是「模型确实填了参数」的唯一证据：这些值不可能由代码从原话里推出来。
        ChatTelemetry.shared.log("[Tool] search_questions args: keywords=\(String(reflecting: rawKeywords)), "
            + "region=\(String(reflecting: rawRegion)), subject=\(String(reflecting: rawSubject)), "
            + "count=\(arguments.count.map { String($0) } ?? "nil") -> limit=\(limit)")

        guard let repository = await Self.repository() else {
            return "题库暂时不可用，稍后再试。"
        }
        let sections = (try? repository.sections()) ?? []

        // ── 参数校验：模型填的值一律先验，不合法就用原话补 ──────────────────
        // 实测 0.6B 会把「河南卷」填进 keywords、把「摩托车能不能上高速」塞进 subject ——
        // 它是按字段顺序抄句子，不是理解槽位。这样的参数拿去嵌入，最近邻 0.5666，
        // 一条都过不了 maxDistance，最后只能回「没找到」。
        // 但地区、科目本来就能用规则从原话判，所以代码兜底，不指望模型一次填对。
        let cleanedKeywords = Self.cleanKeywords(rawKeywords)
        let keywords: String
        if cleanedKeywords.count >= 2, !Self.isScopeOnly(cleanedKeywords, sections: sections) {
            keywords = cleanedKeywords
        } else {
            keywords = Self.cleanKeywords(original)
            ChatTelemetry.shared.log("[Tool] search_questions repair keywords: "
                + "\(String(reflecting: rawKeywords)) -> \(String(reflecting: keywords))（原值不是考点词）")
        }
        guard keywords.count >= 2 else {
            ChatTelemetry.shared.log("[Tool] search_questions rejected: no usable keywords")
            return "没拿到可检索的考点词。keywords 要填题目里的考点本身，"
                + "例如用户问「河南卷里摩托车能不能上高速」，keywords 填「摩托车 上高速」，地区填「河南」。"
        }

        // 地区：模型填的必须是题库认得的地区名，否则从原话解析（「河南」→ 郑州卷）。
        var regionLabel = ""
        var resolvedSection = rawRegion.isEmpty ? nil : SectionMatcher.resolve(rawRegion, sections: sections)
        if resolvedSection != nil {
            regionLabel = rawRegion
        } else if !original.isEmpty {
            resolvedSection = SectionMatcher.resolve(original, sections: sections)
            if resolvedSection != nil {
                regionLabel = SectionMatcher.regionName(original, sections: sections) ?? ""
                ChatTelemetry.shared.log("[Tool] search_questions repair region: "
                    + "\(String(reflecting: rawRegion)) -> \(String(reflecting: regionLabel)), "
                    + "section=\(resolvedSection.map(String.init) ?? "-")")
            }
        }

        // 科目：模型填的不像科目就丢掉，再只认原话里明确的「科目一 / 科四」。
        let modelSubject = Self.subject(from: rawSubject)
        let subject = modelSubject ?? Self.subjectInSentence(original)
        if modelSubject == nil, let subject {
            ChatTelemetry.shared.log("[Tool] search_questions repair subject: "
                + "\(String(reflecting: rawSubject)) -> \(Self.subjectTitle(subject))")
        }

        var matches: [QuestionRepository.Match]
        do {
            matches = try await repository.search(
                keywords,
                // 科目不在向量层过滤（向量组里没有科目维度），多要两条给下面的过滤留余量。
                resolvedSection: resolvedSection,
                topK: subject == nil ? limit : limit + 2,
                maxDistance: RAGConfiguration.maxDistance
            )
        } catch {
            ChatTelemetry.shared.log("[Tool] search_questions failed: \(error)")
            return "题库检索出错了，稍后再试。"
        }

        if let subject {
            let before = matches.count
            matches = matches.filter { $0.question.subject == subject }
            if before != matches.count {
                ChatTelemetry.shared.log("[Tool] search_questions subject filter: \(before) -> \(matches.count)")
            }
        }
        matches = Array(matches.prefix(limit))

        ChatTelemetry.shared.log("[Tool] search_questions: query=\(String(reflecting: keywords)), "
            + "region=\(regionLabel.isEmpty ? "-" : regionLabel), "
            + "section=\(resolvedSection.map(String.init) ?? "-"), hits=\(matches.count), "
            + "id@distance=" + matches.map { "\($0.question.id)@\(String(format: "%.4f", $0.distance))" }
                .joined(separator: ", "))

        guard !matches.isEmpty else {
            return "题库里没有检索到「\(keywords)」相关的题"
                + "（\(Self.scopeText(region: regionLabel, resolvedSection: resolvedSection, subject: subject))）。"
                + "可以换成更短的主题词再问一次，例如「爆胎」「超速」「酒驾」；"
                + "也可以直接报题号，我把原题和解析调出来。"
        }
        return Self.render(matches, region: regionLabel, resolvedSection: resolvedSection,
                           subject: subject, keywords: keywords)
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension SearchQuestionsTool {

    /// 只在「拿条件找题」时触发，并且必须与 `get_question` 互斥。
    ///
    /// 互斥不是审美问题：两个工具同时 required 时 activeTools 是 2 条，
    /// 而 `QwenToolProfile` 只在 `tools.count == 1` 时于一次调用后关闭工具调用，
    /// 于是这一轮永远停在工具模式，模型写不出正文。
    nonisolated func requiresInvocation(for prompt: String) -> Bool {
        let text = ToolRequirement.userFacingQuestion(prompt).filter { !$0.isWhitespace }
        guard !text.isEmpty else { return false }

        // 「第2道」「题号 329724」是确定性的按题取文，交给 get_question 直答。
        guard !GetQuestionTool().requiresInvocation(for: prompt) else {
            ChatTelemetry.shared.log("[Tool] search_questions skip: 题号类请求归 get_question")
            return false
        }
        guard !ChatRequestPolicy.isSmallTalk(text) else { return false }

        if let marker = Self.searchMarkers.first(where: { text.contains($0) }) {
            ChatTelemetry.shared.log("[Tool] search_questions trigger: marker=\(marker)")
            return true
        }
        // 「帮我找几道关于爆胎的题」「找超速的题」靠「找 + 题」这一对。
        // 不能用单个「题」字：驾考提问几乎每句都带「题」，那会把普通答疑全部吃掉。
        if text.contains("找"), text.contains("题") {
            ChatTelemetry.shared.log("[Tool] search_questions trigger: 找+题")
            return true
        }
        if text.contains("有没有"), text.contains("题") {
            ChatTelemetry.shared.log("[Tool] search_questions trigger: 有没有+题")
            return true
        }
        return false
    }

    private static let searchMarkers = [
        "哪道题", "哪几道", "哪几题", "哪些题", "有哪些", "有几道", "列几道", "举几道",
    ]
}

@available(iOS 27.0, macOS 27.0, *)
private extension SearchQuestionsTool {
    /// 交回给模型的数据。一行一道、字段用自然词：
    /// 嵌套 JSON 的 key 名会被 0.6B 抄进正文（实测出现过「（原题溯源：事实依据）」）。
    static func render(
        _ matches: [QuestionRepository.Match],
        region: String,
        resolvedSection: Int?,
        subject: Question.Subject?,
        keywords: String
    ) -> String {
        var lines: [String] = [
            "命中 \(matches.count) 道｜\(scopeText(region: region, resolvedSection: resolvedSection, subject: subject))"
                + "｜主题「\(keywords)」",
        ]
        for (index, match) in matches.enumerated() {
            let item = match.question
            var head = "第\(index + 1)道｜\(kindTitle(item.kind))"
            if let name = item.sectionName, !name.isEmpty {
                head += "｜\(name)"
            }
            lines.append(head)
            lines.append("题干：" + (item.ask ?? ""))
            lines.append("答案：" + answerText(item))
            let explanation = clip(item.explanation)
            if !explanation.isEmpty {
                lines.append("解析：" + explanation)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 「河南」「科目一」这类范围说明。地区没识别出来时如实说按全国找，
    /// 别让模型以为检索被地区约束过。
    static func scopeText(region: String, resolvedSection: Int?, subject: Question.Subject?) -> String {
        var parts: [String] = []
        if region.isEmpty {
            parts.append("地区不限")
        } else if resolvedSection == nil {
            parts.append("地区「\(region)」不在题库范围，按全国找")
        } else {
            parts.append(region)
        }
        parts.append(subject.map { subjectTitle($0) } ?? "科目不限")
        return parts.joined(separator: " · ")
    }

    static func answerText(_ question: Question) -> String {
        if question.kind == .judgment {
            switch question.correctLetters {
            case ["A"]: return "正确"
            case ["B"]: return "错误"
            default: break
            }
        }
        let text = question.correctAnswerText
        return text.isEmpty ? "题库里这道题没有标准答案字段" : text
    }

    /// 解析只取第一句，限 80 字：五道题的解析全塞回去，工具返回会挤爆上下文，
    /// 模型也只会照抄第一段。
    static func clip(_ text: String?, limit: Int = 80) -> String {
        guard let text else { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let first = trimmed.split(whereSeparator: { "。；！？".contains($0) }).first.map(String.init) ?? trimmed
        return String(first.prefix(limit))
    }

    static func subject(from raw: String?) -> Question.Subject? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if text.contains("四") || text.contains("4") { return .four }
        if text.contains("一") || text.contains("1") { return .one }
        return nil
    }

    /// 从原话里认明确说出口的科目。
    /// 只认「科目一 / 科一 / 科目1」这类写法：宽松到认单个「一」「四」，
    /// 会把「第四道」当成科目四 —— 那正是 `subject(from:)` 只用于模型专职字段的原因。
    static func subjectInSentence(_ text: String) -> Question.Subject? {
        for marker in ["科目四", "科目4", "科四", "科4"] where text.contains(marker) { return .four }
        for marker in ["科目一", "科目1", "科一", "科1"] where text.contains(marker) { return .one }
        return nil
    }

    /// 去掉模型一起抄进来的问句成分与范围词，只留考点。
    /// 「科目一超速的题」→「超速」；「河南卷里摩托车能不能上高速」→「摩托车能不能上高速」。
    ///
    /// 只删词、不改写：同义词归一已经是 `QueryNormalizer` 的事，
    /// 这里再动一次会把「变道/变更车道」这类本就并存的表述弄混。
    static func cleanKeywords(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        // 长词先删：「科目一」不能被后面的短词切碎。
        let words = ["帮我找", "帮我", "找几道", "找几题", "有几道", "有哪些题", "有哪些",
                     "哪几道", "哪道题", "哪几题", "几道", "几题", "科目一", "科目四", "科一", "科四",
                     "有没有", "请问", "问题", "的题", "题目", "关于", "相关", "卷"]
        for word in words { text = text.replacingOccurrences(of: word, with: " ") }
        for word in ["的", "里", "呢", "吗", "？", "?", "，", ",", "。", "：", ":", "“", "”"] {
            text = text.replacingOccurrences(of: word, with: " ")
        }
        // 「…上高速，是哪道题？」删掉疑问词后会在末尾留一个孤立的「是」。
        var parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let last = parts.last, last.allSatisfy({ "的是了吗呢".contains($0) }) {
            parts.removeLast()
        }
        return parts.joined(separator: " ")
    }

    /// 只有范围、没有考点：「河南卷」「科目一」「全国」。
    /// 这类词送进嵌入只会拿到 0.5 以上的最近邻，必须退回原话重取考点。
    static func isScopeOnly(_ text: String, sections: [QuestionSection]) -> Bool {
        let compact = text.filter { !$0.isWhitespace }
        guard !compact.isEmpty, compact.count <= 8 else { return false }
        // 题库认得这个地名 → 它指的是哪一卷，不是考什么。
        if SectionMatcher.resolve(compact, sections: sections) != nil { return true }
        if compact.contains("科目") || compact.contains("科一") || compact.contains("科四") { return true }
        return compact == "全国"
    }

    static func subjectTitle(_ subject: Question.Subject) -> String {
        switch subject {
        case .one: "科目一"
        case .four: "科目四"
        }
    }

    static func kindTitle(_ kind: Question.Kind?) -> String {
        switch kind {
        case .judgment: "判断题"
        case .singleChoice: "单选题"
        case .multipleChoice: "多选题"
        case nil: "题目"
        }
    }

    /// 题库实例进程内共享，工具每次调用不去重开库。
    static func repository() async -> QuestionRepository? {
        do {
            return try await MainActor.run { try QuestionRepository.shared() }
        } catch {
            ChatTelemetry.shared.log("[Tool] search_questions repository unavailable: \(error)")
            return nil
        }
    }
}
