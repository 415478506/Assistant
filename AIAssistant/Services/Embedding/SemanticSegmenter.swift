import Foundation
import NaturalLanguage

nonisolated enum SemanticSegmenter {
    /// 把解析正文切成语义完整的片段。
    ///
    /// 优先级：文本自带的列举标记 > 句子边界 > 长度兜底。
    /// 与 `TextChunker.split` 的区别：不会把一个列举项切成两半，
    /// 也不会把两个并列项压进同一条向量。
    static func segments(_ text: String, target: Int = 100) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let items = enumerationItems(trimmed) {
            return items.flatMap { mergeSentences($0, target: target) }
        }
        return mergeSentences(trimmed, target: target)
    }

    /// 按「（一）」「①」「1.」切出并列项；标记少于两个时返回 nil，退化为普通切句。
    private static func enumerationItems(_ text: String) -> [String]? {
        let pattern = "(?=（[一二三四五六七八九十]{1,3}）)|(?=[①②③④⑤⑥⑦⑧⑨⑩])|(?=\\n\\d{1,2}[.、．])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard matches.count >= 2 else { return nil }

        var items: [String] = []
        let head = ns.substring(to: matches[0].range.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !head.isEmpty { items.append(head) }
        for (index, match) in matches.enumerated() {
            let start = match.range.location
            let end = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let item = ns.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !item.isEmpty { items.append(item) }
        }
        return items.count >= 2 ? items : nil
    }

    /// 切句后贪心合并到接近 `target` 字；只有单句超长时才按字数兜底切分。
    private static func mergeSentences(_ text: String, target: Int) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.simplifiedChinese)
        tokenizer.string = text

        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        if sentences.isEmpty { return [text] }

        var out: [String] = []
        var buffer = ""
        for sentence in sentences {
            if sentence.count >= target {
                if !buffer.isEmpty { out.append(buffer); buffer = "" }
                out.append(contentsOf: TextChunker.split(sentence, chunkSize: target, overlap: 0))
                continue
            }
            if !buffer.isEmpty, buffer.count + sentence.count > target {
                out.append(buffer)
                buffer = sentence
            } else {
                buffer += sentence
            }
        }
        if !buffer.isEmpty { out.append(buffer) }
        return out
    }
}
