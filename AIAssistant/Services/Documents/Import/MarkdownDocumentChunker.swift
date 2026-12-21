import Foundation

/// 面向 RAG 的 Markdown 块切分；不依赖文件扩展名。
/// size 是目标大小：不可拆分的单行、标题及围栏可能使片段超过目标。
nonisolated enum MarkdownDocumentChunker {
    static let version = "markdown-blocks-v1"

    static func clean(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        // 保留缩进、行尾两个空格、代码内空行和零宽字符。
        return text.trimmingCharacters(in: .newlines)
    }

    static func chunks(_ text: String, size: Int = 700) -> [String] {
        let lines = clean(text).components(separatedBy: "\n")
        var headings: [(Int, String)] = []
        var output: [String] = []
        var pending = ""
        var i = 0
        func flush() {
            guard !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { pending = ""; return }
            output.append(([headings.map(\.1).joined(separator: "\n"), pending].filter { !$0.isEmpty }).joined(separator: "\n\n"))
            pending = ""
        }
        func add(_ block: String) {
            if !pending.isEmpty && pending.count + block.count + headings.map(\.1).joined().count + 2 > size { flush() }
            pending += (pending.isEmpty ? "" : "\n\n") + block
        }
        func groups(_ rows: [String], budget: Int) -> [String] {
            var result: [String] = [], current: [String] = []
            var length = 0
            for row in rows {
                if !current.isEmpty && length + row.count + 1 > budget {
                    result.append(current.joined(separator: "\n")); current = []; length = 0
                }
                length += row.count + (current.isEmpty ? 0 : 1)
                current.append(row)
            }
            if !current.isEmpty { result.append(current.joined(separator: "\n")) }
            return result
        }
        while i < lines.count {
            let line = lines[i]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { i += 1; continue }
            if let fence = fenceStart(line) {
                var body: [String] = []
                i += 1
                while i < lines.count && !closes(lines[i], fence: fence) { body.append(lines[i]); i += 1 }
                let closing = i < lines.count ? lines[i] : String(repeating: String(fence.marker), count: fence.count)
                if i < lines.count { i += 1 }
                let pieces = groups(body, budget: max(80, size - line.count - closing.count - 10))
                for piece in pieces.isEmpty ? [""] : pieces { add(line + "\n" + piece + "\n" + closing); flush() }
                continue
            }
            var heading: (Int, String)? = atxHeading(line)
            if heading == nil, i + 1 < lines.count, !line.hasPrefix("    "), !line.hasPrefix("\t") {
                let underline = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if underline.count >= 3 && (underline.allSatisfy { $0 == "=" } || underline.allSatisfy { $0 == "-" }) {
                    heading = (underline.first == "=" ? 1 : 2, line + "\n" + lines[i + 1]); i += 1
                }
            }
            if let heading {
                flush()
                while let last = headings.last, last.0 >= heading.0 { headings.removeLast() }
                headings.append(heading)
                // 保留没有正文的标题；下一标题到来时也能看到此上下文。
                if i + 1 == lines.count { output.append(headings.map(\.1).joined(separator: "\n")) }
                i += 1; continue
            }
            if i + 1 < lines.count, line.contains("|"), isTableSeparator(lines[i + 1]) {
                let header = line + "\n" + lines[i + 1]
                i += 2
                var rows: [String] = []
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(lines[i]); i += 1
                }
                for piece in groups(rows, budget: max(80, size - header.count - 10)) {
                    add(header + "\n" + piece); flush()
                }
                if rows.isEmpty { add(header) }
                continue
            }
            if isListItem(line) {
                var item = line
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                i += 1
                while i < lines.count {
                    let next = lines[i]
                    let nextIndent = next.prefix(while: { $0 == " " || $0 == "\t" }).count
                    if isListItem(next) && nextIndent <= indent { break }
                    if nextIndent > indent { item += "\n" + next; i += 1 }
                    else { break }
                }
                add(item); continue
            }
            // 缩进代码块按完整行保留，不把内部 # 当作标题。
            if line.hasPrefix("    ") || line.hasPrefix("\t") {
                var rows = [line]; i += 1
                while i < lines.count && (lines[i].hasPrefix("    ") || lines[i].hasPrefix("\t") || lines[i].isEmpty) {
                    rows.append(lines[i]); i += 1
                }
                for piece in groups(rows, budget: size) { add(piece); flush() }
                continue
            }
            var paragraph = line
            i += 1
            while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                if atxHeading(lines[i]) != nil || fenceStart(lines[i]) != nil || isListItem(lines[i]) { break }
                if i + 1 < lines.count && isTableSeparator(lines[i + 1]) { break }
                paragraph += "\n" + lines[i]; i += 1
            }
            let budget = max(80, size - headings.map(\.1).joined().count - 2)
            // 仅长普通段落退回句末/字符窗口；结构块不使用固定字符重叠。
            for piece in TextChunker.split(paragraph, chunkSize: budget, overlap: 0) { add(piece) }
        }
        flush()
        return output
    }

    private static func atxHeading(_ line: String) -> (Int, String)? {
        let spaces = line.prefix(while: { $0 == " " }).count
        guard spaces <= 3 else { return nil }
        let text = line.dropFirst(spaces)
        let count = text.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(count), text.count == count || text.dropFirst(count).first?.isWhitespace == true else { return nil }
        return (count, line)
    }
    private static func isListItem(_ line: String) -> Bool {
        line.range(of: #"^ {0,3}(?:[-+*]|[0-9]+[.)])\s+"#, options: .regularExpression) != nil
    }
    private static func isTableSeparator(_ line: String) -> Bool {
        let cells = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .split(separator: "|", omittingEmptySubsequences: false)
        return !cells.isEmpty && cells.allSatisfy {
            $0.trimmingCharacters(in: .whitespaces).range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil
        }
    }
    private static func fenceStart(_ line: String) -> (marker: Character, count: Int)? {
        let indent = line.prefix(while: { $0 == " " }).count
        guard indent <= 3 else { return nil }
        let text = line.dropFirst(indent)
        guard let first = text.first, first == "`" || first == "~" else { return nil }
        let count = text.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }
    private static func closes(_ line: String, fence: (marker: Character, count: Int)) -> Bool {
        guard let marker = fenceStart(line), marker.marker == fence.marker, marker.count >= fence.count else { return false }
        return line.trimmingCharacters(in: .whitespaces).dropFirst(marker.count).trimmingCharacters(in: .whitespaces).isEmpty
    }
}
