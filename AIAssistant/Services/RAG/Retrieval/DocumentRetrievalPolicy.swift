import Foundation

nonisolated enum DocumentRetrievalPolicy {
    /// 只有明确指向本地文档的查询才进入 RAG；普通问题不因存在索引而自动检索。
    static func shouldRetrieve(_ text: String) -> Bool {
        let normalized = normalize(text)
        guard !normalized.isEmpty, !isSocial(normalized) else { return false }
        return chineseDocumentTerms.contains { normalized.contains($0) } || hasEnglishDocumentTerm(in: text)
    }

    /// 文档问题之后的简短追问继承上一轮的 RAG 上下文。
    static func shouldRetrieve(for request: StreamRequest) -> Bool {
        guard let current = request.messages.last(where: { $0.role == .user }) else { return false }
        if shouldRetrieve(current.content) { return true }

        let previousUsers = request.messages.dropLast().filter { $0.role == .user }
        guard let previous = previousUsers.last, shouldRetrieve(previous.content) else { return false }
        let normalized = normalize(current.content)
        guard !normalized.isEmpty, !isSocial(normalized) else { return false }
        return followUpTerms.contains { normalized.contains($0) }
    }

    private static let followUpTerms: Set<String> = [
        "那", "它", "这个", "那个", "其中", "这份", "该", "多少", "几", "哪些", "支持", "具体", "更多", "其他"
    ]

    private static let chineseDocumentTerms: Set<String> = [
        "文档", "文件", "资料", "手册", "说明书", "报告", "论文", "合同", "协议", "规范", "笔记",
        "附件", "上传", "导入", "本地", "原文", "正文", "文中", "里面", "其中", "这份", "该文档", "该文件",
        "上述", "参考资料", "知识库", "索引"
    ]

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            .joined()
    }

    private static func isSocial(_ normalized: String) -> Bool {
        ["你好", "您好", "嗨", "哈喽", "hello", "hi", "hey", "谢谢", "谢谢你", "感谢", "再见", "拜拜",
         "早上好", "下午好", "晚上好"].contains(normalized)
    }

    private static func hasEnglishDocumentTerm(in text: String) -> Bool {
        let pattern = #"(?i)(?<![A-Za-z0-9_])(document|file|manual|handbook|uploaded|attachment)(?![A-Za-z0-9_])"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }
}
