import Foundation

/// 页面唯一的向量业务入口。模型负责向量化，repository 负责持久化和查询。
actor DocumentRAGService {
    private let repository: any VectorIndexRepository
    private let embedder: ChineseEmbeddingService
    private let rawDocumentStore: LocalRawDocumentStore

    init(repository: any VectorIndexRepository = JSONVectorIndexRepository(),
         embedder: ChineseEmbeddingService = ChineseEmbeddingService(),
         rawDocumentStore: LocalRawDocumentStore = LocalRawDocumentStore()) {
        self.repository = repository
        self.embedder = embedder
        self.rawDocumentStore = rawDocumentStore
    }

    func hasAssets() async throws -> Bool { try await embedder.hasAssets() }
    func prepare() async throws { try await embedder.prepare() }
    func preview(_ text: String) async throws -> EmbeddingPreview { try await embedder.embed(text) }

    func loadAll() async throws -> [DocumentVectorIndex] {
        let indexes = try await repository.loadAll()
        for index in indexes {
            _ = try index.restoredDocument()
            guard try await embedder.isCompatible(index) else { throw VectorIndexError.incompatible }
        }
        return indexes
    }

    func load() async throws -> DocumentVectorIndex? { try await loadAll().first }

    func delete(documentID: UUID) async throws {
        guard let index = try await repository.loadAll().first(where: { $0.documentID == documentID }) else { return }
        if let sourcePath = index.sourcePath {
            try await rawDocumentStore.removeIfStored(at: URL(fileURLWithPath: sourcePath))
        }
        try await repository.delete(documentID: documentID)
    }

    func index(_ document: ImportedDocument, sourceURL: URL? = nil, progress: @Sendable (Int) async -> Void) async throws -> DocumentVectorIndex {
        var index = try await embedder.buildIndex(for: document, progress: progress)
        index.sourcePath = sourceURL?.path
        index.chunkingVersion = MarkdownDocumentChunker.version
        index.documentName = document.name
        index.characterCount = document.characterCount
        try Task.checkCancellation()
        try await repository.save(index, for: document)
        return index
    }

    /// 用保留的原文件重切分、重新向量化；沿用 documentID，覆盖原索引而不新增重复文档。
    func reprocessLocalDocuments(sourceDirectory: URL = URL.documentsDirectory.appendingPathComponent("doc/rag", isDirectory: true), progress: @Sendable (Int, Int) async -> Void) async throws {
        let indexes = try await repository.loadAll()
        guard !indexes.isEmpty else { return }
        // 先核对全部原文件。缺少原件时不开始写入，避免处理到一半才发现来源缺失。
        var originals: [URL] = []
        for old in indexes {
            try Task.checkCancellation()
            originals.append(try originalFile(for: old, root: sourceDirectory))
        }
        try await prepare()
        for (position, old) in indexes.enumerated() {
            try Task.checkCancellation()
            let url = originals[position]
            let data = try DocumentImporter.readData(url: url)
            guard let text = String(data: data, encoding: .utf8) else { throw DocumentImportError.invalidEncoding }
            let document = try DocumentImporter.prepare(name: old.documentName ?? url.lastPathComponent,
                text: text, documentID: old.documentID)
            _ = try await index(document, sourceURL: url) { _ in }
            await progress(position + 1, indexes.count)
        }
    }

    private func originalFile(for index: DocumentVectorIndex, root: URL) throws -> URL {
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        if let path = index.sourcePath {
            let source = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            if source.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: source.path) {
                return source
            }
        }
        // 旧索引未记录原路径：按文件名和正文匹配，不仅凭同名文件猜测来源。
        var recovered = index.entries.first?.text ?? ""
        var canRecoverLegacy = true
        for entry in index.entries.dropFirst() {
            if recovered.suffix(100) == entry.text.prefix(100) {
                recovered += entry.text.dropFirst(100)
            } else { canRecoverLegacy = false; break }
        }
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.lastPathComponent == index.documentName,
                  let data = try? DocumentImporter.readData(url: url),
                  let text = String(data: data, encoding: .utf8) else { continue }
            if index.chunkingVersion == MarkdownDocumentChunker.version {
                if MarkdownDocumentChunker.chunks(text) == index.entries.map(\.text) { return url }
            } else if canRecoverLegacy {
                let legacy = text.replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .replacingOccurrences(of: "\u{FEFF}", with: "")
                    .replacingOccurrences(of: "\u{200B}", with: "")
                    .components(separatedBy: "\n").map {
                        String($0.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
                    }.joined(separator: "\n")
                    .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if legacy == recovered { return url }
            }
        }
        throw NSError(domain: "DocumentRAG", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "找不到可核对的原文件：\(index.documentName ?? "文档")，请重新选择原文件导入。该文档原索引未被覆盖。"])
    }

    /// 无索引时维持普通聊天；有索引时使用同一个存储入口检索。
    func retrieveForChat(_ query: String) async throws -> [DocumentSearchHit]? {
        guard !(try await loadAll()).isEmpty else { return nil }
        return try await search(query, topK: 6)
    }

    func search(_ query: String, documentID: UUID, topK: Int = 3) async throws -> [DocumentSearchHit] {
        try await search(query, documentIDs: [documentID], topK: topK)
    }

    func search(_ query: String, documentIDs: [UUID]? = nil, topK: Int = 3) async throws -> [DocumentSearchHit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 2000 else { throw DocumentSearchError.invalidQuery }
        let indexes = try await repository.loadAll()
        let selected = indexes.filter { documentIDs == nil || documentIDs!.contains($0.documentID) }
        if let documentIDs, !Set(documentIDs).isSubset(of: Set(indexes.map(\.documentID))) {
            throw VectorIndexError.incompatible
        }
        guard !selected.isEmpty else { return [] }
        for index in selected {
            guard try await embedder.isCompatible(index) else { throw VectorIndexError.incompatible }
        }
        try Task.checkCancellation()
        let preview = try await embedder.embed(query)
        try Task.checkCancellation()
        return try await repository.search(query: preview, documentIDs: documentIDs, topK: topK)
    }
}
