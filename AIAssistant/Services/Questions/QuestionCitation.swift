import Foundation

nonisolated struct QuestionCitation: Identifiable, Hashable, Sendable {
    let number: Int
    let question: Question

    var id: Int { number }
    var urlString: String { "drivebuddy://question/\(question.id)" }

    static func questionID(from url: URL) -> Int64? {
        guard url.scheme == "drivebuddy", url.host == "question",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              url.pathComponents.count == 2,
              let id = Int64(url.lastPathComponent), id > 0 else { return nil }
        return id
    }
}

/// 只链接本轮真实引用；代码、已有链接和未完成的代码围栏保持原样。
nonisolated enum QuestionCitationMarkdown {
    private static let tokens = try! NSRegularExpression(pattern:
        #"(`+).*?(?:\1|$)|!?\[(?:\\.|[^\]\\])*\]\((?:\\.|[^)\\])*\)|(?<![!\\])\[(\d{1,3})\](?!\s*[:(])"#)

    static func render(_ content: String, citations: [QuestionCitation]) -> String {
        guard !citations.isEmpty else { return content }
        let known = citations.reduce(into: [Int: QuestionCitation]()) { $0[$1.number] = $1 }
        var fence: (character: Character, length: Int)?
        return content.components(separatedBy: "\n").map { line in
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix(while: { $0 == first }).count
                if let opening = fence {
                    if first == opening.character, count >= opening.length,
                       trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                        fence = nil
                    }
                    return line
                } else if count >= 3 {
                    fence = (first, count)
                    return line
                }
            }
            guard fence == nil, !line.hasPrefix("    "), !line.hasPrefix("\t") else { return line }
            let result = NSMutableString(string: line)
            for match in tokens.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                let numberRange = match.range(at: 2)
                guard numberRange.location != NSNotFound,
                      let number = Int((line as NSString).substring(with: numberRange)),
                      let citation = known[number] else { continue }
                result.replaceCharacters(in: match.range,
                    with: "[\\[\(number)\\]](\(citation.urlString))")
            }
            return result as String
        }.joined(separator: "\n")
    }
}
