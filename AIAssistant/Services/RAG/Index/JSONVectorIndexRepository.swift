import Foundation

actor JSONVectorIndexRepository: VectorIndexRepository {
    private let directory: URL
    private let legacyURL: URL

    init(url: URL = URL.applicationSupportDirectory.appendingPathComponent("RAG/vectors.json")) {
        legacyURL = url
        directory = url.deletingLastPathComponent().appendingPathComponent("indexes", isDirectory: true)
    }

    private func read(_ url: URL) throws -> DocumentVectorIndex {
        let index = try JSONDecoder().decode(DocumentVectorIndex.self, from: Data(contentsOf: url))
        _ = try index.restoredDocument()
        return index
    }

    func loadAll() throws -> [DocumentVectorIndex] {
        // 将上一版的单文档复制到独立索引中；保留旧文件，不重复添加、不覆盖新索引。
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            let legacy = try read(legacyURL)
            let destination = directory.appendingPathComponent("\(legacy.documentID.uuidString).json")
            if !FileManager.default.fileExists(atPath: destination.path) {
                try write(legacy)
            }
        }
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let index = try read(url)
                guard url.deletingPathExtension().lastPathComponent == index.documentID.uuidString else {
                    throw VectorIndexError.incompatible
                }
                return index
            }
    }

    func load(for document: ImportedDocument) throws -> DocumentVectorIndex? {
        guard let index = try loadAll().first(where: { $0.documentID == document.id }) else { return nil }
        try index.validate(for: document)
        return index
    }

    func search(query: EmbeddingPreview, documentIDs: [UUID]?, topK: Int) throws -> [DocumentSearchHit] {
        guard topK > 0 else { throw VectorIndexError.incompatible }
        let all = try loadAll()
        if let documentIDs, !Set(documentIDs).isSubset(of: Set(all.map(\.documentID))) {
            throw VectorIndexError.incompatible
        }
        let selected = all.filter { documentIDs == nil || documentIDs!.contains($0.documentID) }
        var hits: [DocumentSearchHit] = []
        for index in selected {
            try Task.checkCancellation()
            hits += try DocumentRetriever.rank(query: query, index: index,
                document: index.restoredDocument(), topK: topK)
        }
        return Array(hits.sorted { DocumentRetriever.preferred($0, over: $1, query: query.text) }.prefix(topK))
    }

    func save(_ index: DocumentVectorIndex, for document: ImportedDocument) throws {
        try index.validate(for: document)
        var saved = index
        saved.documentName = document.name
        saved.characterCount = document.characterCount
        try write(saved)
    }

    func delete(documentID: UUID) throws {
        let indexURL = directory.appendingPathComponent("\(documentID.uuidString).json")
        if FileManager.default.fileExists(atPath: indexURL.path) {
            try FileManager.default.removeItem(at: indexURL)
        }

        // 兼容旧版单文档索引：迁移文件与新索引属于同一文档时一起删除。
        if FileManager.default.fileExists(atPath: legacyURL.path),
           let legacy = try? read(legacyURL), legacy.documentID == documentID {
            try FileManager.default.removeItem(at: legacyURL)
        }
    }

    private func write(_ index: DocumentVectorIndex) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(index)
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(index.documentID.uuidString).json"), options: .atomic)
    }
}
