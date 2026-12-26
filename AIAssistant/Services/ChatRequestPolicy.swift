import Foundation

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

    /// 寒暄保留原有 system 指令，移除旧轮次答案，避免小模型复述历史内容。
    /// 只改变发给模型的上下文，界面里的聊天记录保持完整。
    static func modelRequest(for request: StreamRequest) -> StreamRequest {
        guard let current = request.messages.last, current.role == .user else { return request }
        guard isSmallTalk(current.content) else {
            ChatTelemetry.shared.log("[RAG][Policy] 寒暄 false")
            return request
        }
     
        let systemMessages = request.messages.filter { $0.role == .system }
        let streamRequest =  StreamRequest(messages: systemMessages + [
            .init(role: .system, content:
                "你是小智驾（DriveBuddy），中文驾考助教。用户正在日常交流，请用一句简短自然的中文回应，不展开驾考知识，不使用标题、列表或引用编号。"),
            current,
        ])
        ChatTelemetry.shared.log("[RAG][Policy] 寒暄 true \(streamRequest.messages.count)")
        return streamRequest
    }

    static func canonical(_ text: String) -> String {
        let ignored = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters).union(.symbols)
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !ignored.contains($0) }))
    }
}
