import Foundation

/// 把一道题拆成若干语义完整的片段，分别向量化。
/// 答案不进入文本，避免检索片段直接泄露答案。
///
/// v5 相对 v4：
/// 「题干 + 选项」片段不再生成。该片段前段是完整题干、后段是四行选项，
/// 而题干已单独成段，查询命中的几乎总是题干部分；选项行（`A. 12分`）
/// 不会被自然语言查询命中。保留它只会让同一道题占两个邻近向量，
/// 检索时一起进候选再被去重丢掉。
///
/// v3 相对 v2：
/// 1. 题干不再拼【科目一 · 单选题】表头——全库共用常量，占 21% 长度却拉低区分度。
/// 2. 判断题不再生成「题干 + 正确/错误」片段——选项固定，纯噪音（占全库 48%）。
/// 3. 解析先剥开头的《法规名》第 X 条：，再按句读切成不超过 100 字的片段。
/// 4. 知识点不再单独成段——82% 为空，其余基本是解析的子集。
nonisolated enum QuestionEmbeddingText {
    /// 模板版本；修改拼接方式时递增，索引会随之重建。
    static let algorithm = "question-chunk-v5"

    /// 单片段目标长度；超过后按句读边界切分。
    private static let segmentSize = 100

    static func chunks(from question: Question) -> [String] {
        let ask = cleaned(question.ask)
        var chunks: [String] = []

        // 1. 题干单独成段：短查询最容易命中的部分。
        if let ask {
            chunks.append(ask)
        }

        // 2. 解析：剥法条头，超长按句读切段。
        if let explanation = cleaned(question.explanation) {
            let body = strippingCitation(explanation)
            for segment in SemanticSegmenter.segments(body, target: segmentSize) {
                chunks.append("解析：" + segment)
            }
        }

        return chunks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 兼容旧调用：返回拼接后的文本，索引构建请使用 `chunks(from:)`。
    static func make(from question: Question) -> String {
        chunks(from: question).joined(separator: "\n")
    }

    /// 去掉解析开头的《法规名称》第 X 条：。
    ///
    /// 题库里 66% 的解析（非图题 70%）以书名号开头，形如
    /// `《道路交通安全法实施条例》第三十八条：……`。
    /// 法条名与条号对用户查询几乎没有检索价值，却占了开头 20~40 字。
    ///
    /// 只做保守剥离：书名号必须在前 40 字内闭合，剥离后正文不少于 10 字，
    /// 否则原样返回，绝不把内容剪掉。
    private static func strippingCitation(_ text: String) -> String {
        guard text.hasPrefix("《") else { return text }
        let characters = Array(text)
        guard let closing = characters.firstIndex(of: "》"), closing <= 40 else {
            return text
        }

        let afterQuote = closing + 1
        // 书名号后紧跟条号与冒号时，一并去掉。
        var cursor = afterQuote
        let colonLimit = min(characters.count, afterQuote + 20)
        while cursor < colonLimit {
            if characters[cursor] == "：" || characters[cursor] == ":" {
                let rest = String(characters[(cursor + 1)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if rest.count >= 10 { return rest }
                break
            }
            cursor += 1
        }

        // 没有紧跟的冒号：只去掉书名号本身，以及紧随其后的「中」和空白。
        var start = afterQuote
        if start < characters.count, characters[start] == "中" {
            start += 1
        }
        while start < characters.count, characters[start].isWhitespace {
            start += 1
        }
        let rest = String(characters[start...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? text : rest
    }

    private static func cleaned(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}
