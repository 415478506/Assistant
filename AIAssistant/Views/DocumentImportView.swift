import SwiftUI
import UniformTypeIdentifiers

struct DocumentImportView: View {
    @Binding var document: ImportedDocument?
    @Environment(\.dismiss) private var dismiss
    @State private var showsImporter = false
    @State private var isProcessing = false
    @State private var isRestoring = true
    @State private var rawDocumentStore = LocalRawDocumentStore()
    @State private var rag = DocumentRAGService()
    @State private var savedDocuments: [SavedDocumentName] = []
    @State private var status = "正在恢复文档状态…"
    @State private var completedChunks = 0
    @State private var totalChunks = 0
    @State private var errorMessage: String?
    @State private var documentToDelete: SavedDocumentName?
    @State private var showsDeleteConfirmation = false

    private var documentCount: Int { savedDocuments.count }

    private func updateDocumentNames(_ indexes: [DocumentVectorIndex]) {
        savedDocuments = indexes.map {
            SavedDocumentName(id: $0.documentID, name: $0.documentName ?? "未命名文档")
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var fileTypes: [UTType] {
        [.plainText, UTType(filenameExtension: "md") ?? .plainText,
         UTType(filenameExtension: "markdown") ?? .plainText]
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showsImporter = true
                    } label: {
                        Label(documentCount == 0 ? "选择文档" : "添加文档", systemImage: "doc.badge.plus")
                    }
                    .disabled(isProcessing || isRestoring)
                } footer: {
                    Text("支持 UTF-8 的 TXT、Markdown，最大 2 MiB。原文件保存到本机后自动生成向量索引，可继续添加文档，聊天会搜索所有已保存文档。")
                }

                Section("状态") {
                    if isProcessing || isRestoring {
                        if totalChunks > 0 {
                            ProgressView(value: Double(completedChunks), total: Double(totalChunks))
                        } else {
                            ProgressView()
                        }
                    }
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if documentCount > 0 {
                        Button("重新处理本地文档") {
                            isProcessing = true
                            totalChunks = 0
                            status = "正在按 Markdown 结构重建文档索引…"
                            Task { @MainActor in
                                defer { isProcessing = false }
                                do {
                                    try await rag.reprocessLocalDocuments { done, total in
                                        await MainActor.run { status = "已重新处理 \(done) / \(total) 份文档" }
                                    }
                                    let indexes = try await rag.loadAll()
                                    updateDocumentNames(indexes)
                                    status = "重建完成，已保存 \(indexes.count) 份文档"
                                } catch {
                                    status = "重建未完成：\(error.localizedDescription)"
                                    errorMessage = error.localizedDescription
                                }
                            }
                        }
                        .disabled(isProcessing || isRestoring)
                    }
                }

                if !savedDocuments.isEmpty {
                    Section("已导入文档（\(documentCount)）") {
                        ForEach(savedDocuments) { item in
                            Label(item.name, systemImage: "doc.text")
                                .textSelection(.enabled)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        documentToDelete = item
                                        showsDeleteConfirmation = true
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isProcessing)
                }
            }
            .interactiveDismissDisabled(isProcessing)
            .alert("删除文档？", isPresented: $showsDeleteConfirmation) {
                Button("删除", role: .destructive) {
                    if let documentToDelete {
                        deleteDocument(documentToDelete)
                    }
                }
                Button("取消", role: .cancel) {
                    documentToDelete = nil
                }
            } message: {
                Text("将删除该文档的原文件和向量索引。")
            }
            .task {
                defer { isRestoring = false }
                do {
                    let indexes = try await rag.loadAll()
                    updateDocumentNames(indexes)
                    if let index = indexes.first {
                        document = try index.restoredDocument()
                        status = "已保存 \(indexes.count) 份文档，共 \(indexes.reduce(0) { $0 + $1.entries.count }) 个片段"
                    } else {
                        status = "请选择文档"
                    }
                } catch {
                    status = "恢复失败，请重新选择文档：\(error.localizedDescription)"
                }
            }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: fileTypes) { result in
                switch result {
                case .success(let url):
                    isProcessing = true
                    completedChunks = 0
                    totalChunks = 0
                    status = "正在保存原文件…"
                    Task { @MainActor in
                        defer { isProcessing = false; totalChunks = 0 }
                        do {
                            let savedURL = try await rawDocumentStore.save(from: url)
                            status = "原文件已保存，正在转换文档…"
                            let imported = try await DocumentImporter.load(url: savedURL)
                            status = "正在准备中文向量模型，首次使用可能需要联网下载…"
                            try await rag.prepare()
                            totalChunks = imported.chunks.count
                            status = "正在生成向量 0 / \(totalChunks)…"
                            _ = try await rag.index(imported, sourceURL: savedURL) { count in
                                await MainActor.run {
                                    completedChunks = count
                                    status = count == totalChunks
                                        ? "向量生成完成，正在保存索引…"
                                        : "正在生成向量 \(count) / \(totalChunks)…"
                                }
                            }
                            document = imported
                            let indexes = try await rag.loadAll()
                            updateDocumentNames(indexes)
                            status = "已保存 \(documentCount) 份文档；新增：\(imported.name)"
                        } catch {
                            status = "处理失败：\(error.localizedDescription)"
                            errorMessage = error.localizedDescription
                        }
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .alert("文档处理失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func deleteDocument(_ item: SavedDocumentName) {
        isProcessing = true
        status = "正在删除 \(item.name)…"
        Task { @MainActor in
            defer {
                isProcessing = false
                documentToDelete = nil
            }
            do {
                try await rag.delete(documentID: item.id)
                savedDocuments.removeAll { $0.id == item.id }
                if document?.id == item.id { document = nil }
                status = savedDocuments.isEmpty ? "请选择文档" : "已删除 \(item.name)"
            } catch {
                status = "删除失败：\(error.localizedDescription)"
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct SavedDocumentName: Identifiable {
    let id: UUID
    let name: String
}
