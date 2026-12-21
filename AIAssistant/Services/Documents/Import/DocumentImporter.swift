import Foundation

nonisolated enum DocumentImportError: LocalizedError {
    case unsupportedType
    case tooLarge
    case invalidEncoding
    case emptyDocument

    var errorDescription: String? {
        switch self {
        case .unsupportedType: "请选择 TXT 或 Markdown 文档"
        case .tooLarge: "文档不能超过 2 MiB，请先拆成较小文件"
        case .invalidEncoding: "无法按 UTF-8 读取，请将文档另存为 UTF-8 格式"
        case .emptyDocument: "文档清洗后没有可用文本"
        }
    }
}

nonisolated enum DocumentImporter {
    static let maximumBytes = 2 * 1024 * 1024
    private static let readChunkSize = 64 * 1024

    /// 先检查大小，再一次性读取合法文件并进行 UTF-8 解码和 Markdown 切分。
    static func load(url: URL) async throws -> ImportedDocument {
        try await Task.detached(priority: .userInitiated) {
            let data = try readData(url: url)
            guard let text = String(data: data, encoding: .utf8) else {
                throw DocumentImportError.invalidEncoding
            }
            return try prepare(name: url.lastPathComponent, text: text)
        }.value
    }

    /// 先检查文件元数据，再一次性读取文件内容，不进行文本转换。
    static func readData(url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try validateMetadata(url: url)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumBytes else { throw DocumentImportError.tooLarge }
        return data
    }

    /// 只检查文件类型和元数据大小，不打开文件内容。
    static func validate(url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try validateMetadata(url: url)
    }

    /// 先用文件元数据检查大小，通过后才以 64 KiB 为单位读取。
    static func forEachChunk(url: URL, _ body: (Data) throws -> Void) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try validateMetadata(url: url)

        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }

        var totalBytes = 0
        while true {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: readChunkSize), !chunk.isEmpty else { break }
            totalBytes += chunk.count
            guard totalBytes <= maximumBytes else { throw DocumentImportError.tooLarge }
            try body(chunk)
        }
    }

    private static func validateMetadata(url: URL) throws {
        guard ["txt", "md", "markdown"].contains(url.pathExtension.lowercased()) else {
            throw DocumentImportError.unsupportedType
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileSize = attributes[.size] as? NSNumber else {
            throw CocoaError(.fileReadUnknown)
        }
        guard fileSize.int64Value <= Int64(maximumBytes) else {
            throw DocumentImportError.tooLarge
        }
    }

    static func prepare(name: String, text: String, documentID: UUID = UUID()) throws -> ImportedDocument {
        let cleaned = clean(text)
        let meaningful = cleaned.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !meaningful.isEmpty else { throw DocumentImportError.emptyDocument }
        let chunks = MarkdownDocumentChunker.chunks(cleaned).enumerated().map { index, text in
            DocumentChunk(id: UUID(), documentID: documentID, index: index, text: text)
        }
        return ImportedDocument(id: documentID, name: name, characterCount: cleaned.count, chunks: chunks)
    }

    static func clean(_ text: String) -> String {
        MarkdownDocumentChunker.clean(text)
    }

}
