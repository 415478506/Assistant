import Foundation

/// 当前阶段保存一份文档。原始文件无需保留访问权限，重启后从 App 沙盒恢复片段。
actor LocalDocumentStore {
    private let url: URL

    init(url: URL = URL.applicationSupportDirectory
        .appendingPathComponent("RAG", isDirectory: true)
        .appendingPathComponent("document.json")) {
        self.url = url
    }

    func load() throws -> ImportedDocument? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let archive = try JSONDecoder().decode(DocumentArchive.self, from: data)
        guard archive.version == 1 else { throw DocumentStoreError.unsupportedVersion }
        try validate(archive.document)
        return archive.document
    }

    func save(_ document: ImportedDocument) throws {
        try validate(document)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(DocumentArchive(version: 1, document: document))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 先写临时文件再替换，避免进程退出时留下只写了一半的 JSON。
        try data.write(to: url, options: .atomic)
    }

    private func validate(_ document: ImportedDocument) throws {
        guard !document.name.isEmpty, document.characterCount > 0, !document.chunks.isEmpty,
              Set(document.chunks.map(\.id)).count == document.chunks.count else {
            throw DocumentStoreError.invalidDocument
        }
        for (index, chunk) in document.chunks.enumerated() {
            guard chunk.documentID == document.id, chunk.index == index,
                  !chunk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DocumentStoreError.invalidDocument
            }
        }
    }
}

nonisolated private struct DocumentArchive: Codable {
    let version: Int
    let document: ImportedDocument
}

nonisolated enum DocumentStoreError: LocalizedError {
    case unsupportedVersion
    case invalidDocument

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion: "保存的文档版本暂不支持，请使用兼容版本的 App 打开"
        case .invalidDocument: "保存的文档片段不完整或格式不正确，请重新导入"
        }
    }
}
