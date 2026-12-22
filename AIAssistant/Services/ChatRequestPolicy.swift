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

    static func isSmallTalk(_ query: String) -> Bool {
        smallTalk.contains(canonical(query))
    }

    static func shouldRetrieve(for query: String) -> Bool {
        let text = canonical(query)
        return !text.isEmpty && !smallTalk.contains(text)
    }

    /// 寒暄不需要题库格式要求或旧轮次答案，避免小模型将它们复述成回复。
    /// 只改变发给模型的上下文，界面里的聊天记录保持完整。
    static func modelRequest(for request: StreamRequest) -> StreamRequest {
        guard let current = request.messages.last, current.role == .user,
              isSmallTalk(current.content) else { return request }
        return StreamRequest(messages: [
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
