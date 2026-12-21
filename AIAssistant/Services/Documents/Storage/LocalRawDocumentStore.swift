import Foundation

/// 流式保存原文件；每次导入使用独立目录，避免覆盖同名文档。
actor LocalRawDocumentStore {
    private let directory: URL

    init(directory: URL = URL.documentsDirectory.appendingPathComponent("doc/rag", isDirectory: true)) {
        self.directory = directory
    }

    func save(from source: URL) throws -> URL {
        try DocumentImporter.validate(url: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileName = try uniqueFileName(for: source.lastPathComponent, excluding: source)
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(fileName)
        let temporary = folder.appendingPathComponent(".importing-\(UUID().uuidString)")
        do {
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = try FileHandle(forWritingTo: temporary)
            defer { try? output.close() }
            try DocumentImporter.forEachChunk(url: source) { chunk in
                try output.write(contentsOf: chunk)
            }
            try output.close()
            try FileManager.default.moveItem(at: temporary, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func removeIfStored(at source: URL) throws {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let file = source.resolvingSymlinksInPath().standardizedFileURL
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent() == root,
              file.path.hasPrefix(root.path + "/"),
              FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    private func uniqueFileName(for original: String, excluding source: URL) throws -> String {
        let sourcePath = source.standardizedFileURL.path
        var existingNames = Set<String>()
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.standardizedFileURL.path != sourcePath else { continue }
            existingNames.insert(url.lastPathComponent)
        }

        let originalURL = URL(fileURLWithPath: original)
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let extensionName = originalURL.pathExtension
        func name(_ suffix: Int?) -> String {
            let value = suffix.map { "\(stem)_\($0)" } ?? stem
            return extensionName.isEmpty ? value : "\(value).\(extensionName)"
        }

        var candidate = name(nil)
        var suffix = 1
        while existingNames.contains(candidate) {
            candidate = name(suffix)
            suffix += 1
        }
        return candidate
    }
}
