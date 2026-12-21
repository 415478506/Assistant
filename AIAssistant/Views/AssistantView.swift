import SwiftUI
import MarkdownUI

struct AssistantView: View {
    @ObservedObject var vm: AssistantVM
    @State private var inputText = ""
    @State private var showsDocuments = false
    @State private var importedDocument: ImportedDocument?
    @FocusState private var isInputFocused: Bool
    private let bottomAnchor = "chat-bottom"

    @Environment(\.colorScheme) private var colorScheme

    private var background: Color { Color(uiColor: .systemGroupedBackground) }
    private var surface: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private var userBubble: Color { Color.accentColor.opacity(colorScheme == .dark ? 0.30 : 0.14) }
    private var separator: Color { Color.primary.opacity(0.08) }
    private var iconBackground: Color { Color.primary }
    private var iconForeground: Color { Color(uiColor: .systemBackground) }

    var body: some View {
        VStack(spacing: 0) {
            header
            conversation
            composer
        }
        .background(background.ignoresSafeArea())
        .foregroundStyle(Color.primary)
        .sheet(isPresented: $showsDocuments) {
            DocumentImportView(document: $importedDocument)
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if vm.messages.isEmpty {
                    welcome
                } else {
                    LazyVStack(spacing: 24) {
                        ForEach(vm.messages) { message in
                            messageRow(message)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchor)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 28)
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollBounceBehavior(.always, axes: .vertical)
            .scrollDismissesKeyboard(.never)
            // 点列表空白处收起键盘；手势只挂在列表上，不覆盖下方输入框。
            .onTapGesture {
                isInputFocused = false
            }
            .onChange(of: vm.messages.last?.id) { _, _ in
                proxy.scrollTo(bottomAnchor, anchor: .bottom)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 2) {
                Text("AI 助手")
                    .font(.headline)
                Text("随时为你解答")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                isInputFocused = false
                showsDocuments = true
            } label: {
                Image(systemName: "doc.text")
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Circle()
                .fill(vm.isLoading ? .orange : .green)
                .frame(width: 8, height: 8)
                .offset(x: 3)
            Text(vm.isPreparingModel ? "模型加载中" : (vm.isLoading ? "正在回复" : "在线"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .offset(x: -2) // 文字往左挪一点
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(surface.opacity(0.96))
        .overlay(alignment: .bottom) { Rectangle().fill(separator).frame(height: 1) }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(iconForeground)
                .frame(width: 62, height: 62)
                .background(iconBackground, in: RoundedRectangle(cornerRadius: 20))
            Text("有什么可以帮你？")
                .font(.title2.weight(.semibold))
            Text("你可以向我提问、想法，或一起解决问题。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        Group {
            if message.content.isEmpty && message.status == .paused {
                Label("已暂停", systemImage: "pause.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(alignment: .top, spacing: 10) {
            if message.role == .user { Spacer(minLength: 42) }

            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 7) {
                if !message.content.isEmpty {
                    messageContent(message)
                        // Recreate MarkdownUI after streaming ends so LazyVStack recalculates its height immediately.
                        .id(message.status)
                        .textSelection(.enabled)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 11)
                        .background {
                            RoundedRectangle(cornerRadius: 18)
                                .fill(message.role == .user ? userBubble : surface)
                        }
                }

                if message.status == .streaming {
                    TypingIndicator()
                        .padding(.top, 6)
                        .padding(.horizontal, 12)
                } else if message.status == .paused {
                    Label("已暂停", systemImage: "pause.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                } else if message.status == .failed {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(message.errorType ?? "错误")：\(message.errorReason ?? "未知原因")")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(
                maxWidth: message.content.isEmpty ? nil : 520,
                alignment: message.role == .user ? .trailing : .leading
            )

            if message.role == .assistant {
                Spacer(minLength: 24)
            }
                }
                .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("给 AI 助手发送消息…", text: $inputText, axis: .vertical)
                .focused($isInputFocused)
                .textFieldStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(minHeight: 46)

            Button {
                if vm.isLoading {
                    vm.pause()
                } else {
                    let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    vm.send(text: text)
                    inputText = ""
                }
            } label: {
                Image(systemName: vm.isLoading ? "pause.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(vm.isLoading ? Color.orange : Color.accentColor, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!vm.isLoading && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(5)
            .accessibilityLabel(vm.isLoading ? "暂停生成" : "发送消息")
        }
        .background(surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(separator, lineWidth: 1))
        .shadow(color: .black.opacity(0.05), radius: 14, y: 4)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(background)
    }

    private func messageContent(_ message: ChatMessage) -> some View {
        Group {
            if message.role == .user {
                Text(message.content)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Markdown(message.content)
                    .font(.body)
                    .markdownTheme(compactMarkdownTheme)
                    .markdownCodeSyntaxHighlighter(ChatCodeSyntaxHighlighter())
                    .background(Color.clear)
            }
        }
    }

    private var compactMarkdownTheme: Theme {
        Theme.gitHub
            // 普通正文、标题、引用：清除背景
            .text {
                ForegroundColor(.primary)
                BackgroundColor(.clear)
            }
            // ✅ 行内代码 + 代码块内部文字，恢复背景
            .codeBlock { configuration in
                ScrollView(.horizontal) {
                    configuration.label
                        .fixedSize(horizontal: false, vertical: true)
                        .markdownTextStyle {
                            FontFamilyVariant(.monospaced)
                            FontSize(.em(0.85))
                        }
                        .padding(12)
                }
                .background(background) // 代码块依然保留你自己的surface背景
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(separator, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .markdownMargin(top: .zero, bottom: .em(1))
            }
            .heading1 { configuration in
                configuration.label
                    .markdownMargin(top: .rem(1), bottom: .rem(0.45))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.3))
                        BackgroundColor(.clear) // 标题也要清背景
                    }
            }
            .heading2 { configuration in
                configuration.label
                    .markdownMargin(top: .rem(0.85), bottom: .rem(0.4))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.15))
                        BackgroundColor(.clear)
                    }
            }
            .heading3 { configuration in
                configuration.label
                    .markdownMargin(top: .rem(0.7), bottom: .rem(0.35))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.05))
                        BackgroundColor(.clear)
                    }
            }
            // 👉 如果有引用块 >，也要清除引用块默认灰色背景
            .blockquote { config in
                config.label
                    .markdownTextStyle {
                        BackgroundColor(.clear)
                    }
                    .markdownMargin(top: .em(0.3), bottom: .em(0.3))
            }
    }


}

private struct ChatCodeSyntaxHighlighter: CodeSyntaxHighlighter {
    func highlightCode(_ code: String, language: String?) -> Text {
        var result = AttributedString(code)
        let rules: [(String, Color)] = [
            (#"\b(func|let|var|if|else|guard|return|for|while|in|struct|class|enum|import|switch|case|break|continue|async|await|throws|try|throw|nil|true|false|self|init|private|public|static|const|def|from|as|is|not|and|or)\b"#, .purple),
            (#"\b\d+(?:\.\d+)?\b"#, .orange),
            (#"\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'"#, .green),
            (#"//[^\n]*|/\*[\s\S]*?\*/"#, .secondary)
        ]

        for (pattern, color) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = regex.matches(in: code, range: NSRange(code.startIndex..., in: code))
            for match in matches {
                guard let range = Range(match.range, in: result) else { continue }
                result[range].foregroundColor = color
            }
        }

        return Text(result)
    }
}

private struct TypingIndicator: View {
    @State private var activeDot = 0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color.secondary.opacity(activeDot == index ? 0.9 : 0.28))
                    .frame(width: 7, height: 7)
                    .scaleEffect(activeDot == index ? 1.15 : 0.82)
            }
        }
        .frame(height: 18)
        .accessibilityLabel("正在生成")
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled else { break }
                withAnimation(.easeInOut(duration: 0.22)) {
                    activeDot = (activeDot + 1) % 3
                }
            }
        }
    }
}
