import Foundation
import SwiftUI

/// 演示用：本次问答的链路日志。
/// 屏幕只放本轮（内存快照），全量在 Documents/aiassistant.log，可导出后慢慢看。
/// 这里不解析、不做结构化 —— 先把真实的 debugLog 原样摊给面试官看。
struct LogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = LocalLog.shared.fullText
    /// 清空之后文件还在但长度为 0，此时不给导出入口，避免分享一个空文件。
    private var hasFile: Bool {
        guard let attributes = try? FileManager.default
                .attributesOfItem(atPath: LocalLog.shared.fileURL.path),
              let size = attributes[.size] as? Int else { return false }
        return size > 0
    }

    /// 一屏 40k 字符按行拆：整块 Text 只能一个颜色，拆行才能让标签、正文、
    /// 跳过的分支、失败的调用各归各色，眼睛可以直接顺着标签跳读。
    private var lines: [String] {
        text.components(separatedBy: "\n")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        LogLine(line: line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(LogPalette.background)
            .navigationTitle("本次链路日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空", role: .destructive) {
                        LocalLog.shared.clear()
                        text = LocalLog.shared.currentTurnText
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    if hasFile {
                        ShareLink(item: LocalLog.shared.fileURL) {
                            Label("导出完整日志", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// 日志面板配色：只区分四种东西，颜色一多就又变成看不懂的一片。
private enum LogPalette {
    static let background = Color(red: 0.039, green: 0.055, blue: 0.121)
    /// 行首标签：[RAG][Nearest]、[Qwen]、[Prompt]
    static let tag = Color(red: 0.40, green: 0.84, blue: 0.78)
    /// 正文压暗，让标签跳出来
    static let body = Color.white.opacity(0.62)
    /// 轮次分隔线
    static let separator = Color(red: 1.0, green: 0.72, blue: 0.35)
    /// 走了但没走通的分支：skip / no match / 不可用
    static let warning = Color(red: 1.0, green: 0.82, blue: 0.42)
    /// 失败：failed / error / 失败
    static let failure = Color(red: 1.0, green: 0.46, blue: 0.46)

    /// 整行着色优先于标签着色；返回 nil 表示这行按「标签 + 正文」两段上色。
    static func tint(for line: String) -> Color? {
        let lower = line.lowercased()
        if lower.contains("failed") || lower.contains("error") || line.contains("失败") {
            return failure
        }
        if lower.contains("skip") || lower.contains("no match") || line.contains("不可用") {
            return warning
        }
        return nil
    }
}

private struct LogLine: View {
    let line: String

    var body: some View {
        Group {
            if line.hasPrefix("────") {
                // 一轮和一轮之间隔开，演示时手指停在哪一轮一眼可辨。
                Text(line)
                    .foregroundStyle(LogPalette.separator)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
            } else if line.isEmpty {
                Text(" ")
            } else {
                Text(attributed)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attributed: AttributedString {
        let (tag, rest) = Self.splitTags(line)
        if let tint = LogPalette.tint(for: line) {
            var whole = AttributedString(line)
            whole.foregroundColor = tint
            return whole
        }
        var head = AttributedString(tag)
        head.foregroundColor = LogPalette.tag
        var tail = AttributedString(rest)
        tail.foregroundColor = LogPalette.body
        return head + tail
    }

    /// 切出行首连续的方括号标签：`[RAG][题库统计] begin: ...` → `[RAG][题库统计]` + 余下正文。
    private static func splitTags(_ line: String) -> (String, String) {
        var index = line.startIndex
        while index < line.endIndex, line[index] == "[" {
            guard let close = line[index...].firstIndex(of: "]") else { break }
            index = line.index(after: close)
        }
        return (String(line[line.startIndex..<index]), String(line[index...]))
    }
}

