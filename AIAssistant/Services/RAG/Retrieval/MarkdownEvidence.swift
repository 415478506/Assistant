import Foundation

nonisolated enum MarkdownEvidence {
    /// 从中英文混合问题中提取英文实体，不要求整条问题就是英文名。
    static func entityTerms(_ query: String?) -> [String] {
        guard let query else { return [] }
        let regex = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])[A-Za-z][A-Za-z0-9._-]{1,39}(?![A-Za-z0-9_])"#)
        let text = query as NSString
        let stopwords: Set<String> = ["what", "which", "is", "the", "an", "of", "to", "does", "do", "please", "tell", "me", "about", "and", "in", "for"]
        var seen = Set<String>()
        return regex.matches(in: query, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let term = text.substring(with: match.range).trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
            let key = term.lowercased()
            guard term.count >= 2, !stopwords.contains(key), seen.insert(key).inserted else { return nil }
            return term
        }
    }

    static func proseLines(_ text: String, removeInlineCode: Bool = false) -> [String] {
        var fence: (Character, Int)?
        var result: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                if count >= 3 {
                    if let current = fence {
                        if current.0 == first && count >= current.1 && trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
                    } else { fence = (first, count) }
                    continue
                }
            }
            guard fence == nil, !line.hasPrefix("    "), !line.hasPrefix("\t"), !trimmed.isEmpty else { continue }
            result.append(removeInlineCode ? line.replacingOccurrences(of: #"`+[^`]*`+"#, with: "", options: .regularExpression) : line)
        }
        return result
    }

    static func keywordBonus(text: String, query: String?) -> Double {
        let terms = entityTerms(query)
        guard !terms.isEmpty else { return 0 }
        let matches = proseLines(text, removeInlineCode: true).filter { line in
            terms.contains { line.range(of: $0, options: .caseInsensitive) != nil }
        }.count
        return Double(min(matches, 2)) * 0.12
    }

    static func topicExcerpt(_ text: String, query: String, limit: Int) -> String? {
        let terms = entityTerms(query)
        guard !terms.isEmpty else { return nil }
        let lines = proseLines(text)
        let related = lines.filter { line in
            terms.contains { line.range(of: $0, options: .caseInsensitive) != nil }
        }
        guard !related.isEmpty else { return nil }
        // 先保留直接提到主题的完整句，再补标题；不把半截代码当作主题说明。
        var selected: [String] = []
        var remaining = limit
        for line in related + lines.filter({ $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) {
            guard !selected.contains(line), line.count + 1 <= remaining else { continue }
            selected.append(line)
            remaining -= line.count + 1
        }
        return selected.isEmpty ? nil : selected.joined(separator: "\n")
    }
}
