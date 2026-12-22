import Foundation

/// 通用文本窗口切分；不负责文件读取、清洗或持久化。
nonisolated enum TextChunker {
    static func split(_ text: String, chunkSize: Int = 700, overlap: Int = 100) -> [String] {
        precondition(chunkSize > 0 && overlap >= 0 && overlap < chunkSize)
        let characters = Array(text)
        var chunks: [String] = []
        var start = 0
        let boundaries: Set<Character> = ["\n", "。", "！", "？", ".", "!", "?", ";", "；", " "]
        while start < characters.count {
            var end = min(start + chunkSize, characters.count)
            if end < characters.count {
                let lower = start + max(chunkSize / 2, overlap + 1)
                if lower < end, let boundary = (lower..<end).last(where: { boundaries.contains(characters[$0]) }) {
                    end = boundary + 1
                }
            }
            let chunk = String(characters[start..<end])
            if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(chunk)
            }
            guard end < characters.count else { break }
            start = end - overlap
        }
        return chunks
    }
}
