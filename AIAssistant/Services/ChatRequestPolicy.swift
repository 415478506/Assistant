import Foundation

/// 题库统计类提问的解析结果：问的是题库本身有多少题，不是驾考知识。
nonisolated struct QuestionBankQuery: Sendable, Equatable {
    /// 提问里点到的科目；为空表示没限定科目。
    let subjects: [Question.Subject]
    /// 提问里点到的、题库不覆盖的科目原文（科目二 / 科目三）。
    let uncoveredSubject: String?
}

/// 只跳过明确的寒暄整句；“你好，红灯可以右转吗”仍需查询题库。
nonisolated enum ChatRequestPolicy {
    private static let smallTalk: Set<String> = [
        "你好", "您好", "你好啊", "你好呀", "哈喽", "嗨", "在吗", "早", "早安", "早上好",
        "中午好", "下午好", "晚上好", "晚安", "你好小智驾", "小智驾你好",
        "谢谢", "谢谢你", "感谢", "多谢", "好的", "好", "收到", "明白了", "知道了",
        "再见", "拜拜", "回头见", "hello", "hi", "hey", "goodmorning", "goodevening",
        "thanks", "thankyou", "ok", "okay", "bye", "goodbye",
    ]

    /// 纯元指令：要求复述/整理上文，资料里没有「我刚才说了什么」，必须走带历史的普通问答。
    private static let recapMarkers = [
        "整理成", "总结一下", "总结成", "复述一下", "再说一遍", "重复一遍", "列成清单",
    ]

    /// 统计意图的触发词。必须有其中之一，否则「红灯可以右转吗」这类正常提问会被误抓。
    private static let statMarkers = [
        "多少条", "多少题", "多少道", "几道题", "几道", "几题",
        "一共有多少", "一共多少", "总共有多少", "总共多少", "共有多少",
        "题目数量", "题量", "统计一下",
    ]

    /// 科目说法 → 科目。「题目一」是口语，只在已判定为统计意图时才认。
    private static let subjectMarkers: [(String, Question.Subject)] = [
        ("科目一", .one), ("科目1", .one), ("科一", .one), ("题一", .one), ("题目一", .one),
        ("科目四", .four), ("科目4", .four), ("科四", .four), ("题四", .four), ("题目四", .four),
    ]

    /// 题库只有科目一和科目四的笔试题，科目二三是实操考试。
    private static let uncoveredMarkers = [
        "科目二", "科目2", "科二", "科目三", "科目3", "科三",
    ]

    static func isSmallTalk(_ query: String) -> Bool {
        smallTalk.contains(canonical(query))
    }

    static func shouldRetrieve(for query: String) -> Bool {
        let text = canonical(query)
        // canonical 只用于分类；删掉的空白、逗号等标点和符号不会改写检索原文。
        let reason: String
        if text.isEmpty {
            reason = "empty"
        } else if smallTalk.contains(text) {
            reason = "smallTalk"
        } else if let marker = recapMarkers.first(where: { text.contains($0) }) {
            reason = "recap(\(marker))"
        } else {
            reason = "eligible"
        }
        debugLog("[RAG][Policy] retrieve: original=\(String(reflecting: query)), canonical=\(String(reflecting: text)), reason=\(reason)")
        return reason == "eligible"
    }

    /// 识别「这个题库有多少条题」这类元查询，供统计分支使用。
    ///
    /// 为什么要单独拦：实测 4456 条题干里「江苏」命中 0 次，地区只存在于 section 列。
    /// 所以「江苏省科目一有多少条」进向量检索时拿不到任何地区信号，只会匹配到
    /// 「题目 / 多少 / 条」这些噪音，模型看着 5 条无关题编一个数字。
    /// 这类问题只能走 SQL 聚合，并且答案不能过模型。
    static func questionBankQuery(for query: String) -> QuestionBankQuery? {
        let text = canonical(query)
        guard !text.isEmpty else {
            return nil
        }

        // 只认组合信号，避免「红灯有多少种」「这种题目有多少」被误抓成统计。
        // 「多少条 / 多少题 / 多少道」自带宾语；光说「有多少」时必须搭配「题库」。
        let hasCountWord = statMarkers.contains { text.contains($0) }
        let hasBankWord = text.contains("题库") && (text.contains("多少") || text.contains("几"))
        guard hasCountWord || hasBankWord else {
            return nil
        }

        var subjects: [Question.Subject] = []
        for (marker, subject) in subjectMarkers where text.contains(marker) {
            if !subjects.contains(subject) { subjects.append(subject) }
        }

        let intent = QuestionBankQuery(
            subjects: subjects,
            uncoveredSubject: uncoveredMarkers.first { text.contains($0) })
        return intent
    }

    /// 寒暄保留原有 system 指令，移除旧轮次答案，避免小模型复述历史内容。
    /// 只改变发给模型的上下文，界面里的聊天记录保持完整。
    static func modelRequest(for request: StreamRequest) -> StreamRequest {
        guard let current = request.messages.last, current.role == .user else { return request }
        guard isSmallTalk(current.content) else {
            ChatTelemetry.shared.log("[RAG][Policy] 寒暄 false")
            return request
        }
        ChatTelemetry.shared.log("[RAG][Policy] 寒暄 true")
        let systemMessages = request.messages.filter { $0.role == .system }
        return StreamRequest(messages: systemMessages + [
            .init(role: .system, content:
                "你是小智驾（DriveBuddy），中文驾考助教。用户正在日常交流，请用一句简短自然的中文回应，不展开驾考知识，不使用标题、列表或引用编号。"),
            current,
        ])
    }

    private static func canonical(_ text: String) -> String {
        let ignored = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters).union(.symbols)
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !ignored.contains($0) }))
    }
}
