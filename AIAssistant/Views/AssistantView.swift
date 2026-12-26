import Foundation
import SwiftUI
import MarkdownUI

struct AssistantView: View {
    @ObservedObject var vm: AssistantVM
    @State private var inputText = ""
    @State private var selectedQuestion: Question?
    /// 演示开关的界面镜像；真实判定仍在 DemoMode，长按问候语切换。
    @State private var demoMode = DemoMode.forceLocal
    /// 本次问答的链路日志面板。
    @State private var showsLog = false
    @FocusState private var isInputFocused: Bool
    private let bottomAnchor = "chat-bottom"

    private let background = Color(red: 0.039, green: 0.055, blue: 0.121)
    private let surface = Color(red: 0.086, green: 0.110, blue: 0.196)
    private let accent = Color(red: 0.231, green: 0.529, blue: 1.0)
    private let stroke = Color.white.opacity(0.07)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            greeting
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 14)

            if vm.messages.isEmpty {
                Spacer(minLength: 0)
            } else {
                conversation
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(item: $selectedQuestion) { question in
            QuestionCardView(question: question)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    private var greeting: some View {
        HStack(spacing: 14) {
            // 点图标看本次问答的链路日志；长按整块切换演示模式。
            Button {
                isInputFocused = false
                showsLog = true
            } label: {
                Image(systemName: "steeringwheel")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(
                        Circle().fill(
                            LinearGradient(
                                colors: [accent, Color(red: 0.36, green: 0.84, blue: 0.79)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                    )
                    .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 1))
                    .shadow(color: accent.opacity(0.45), radius: 16)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看本次链路日志")

            VStack(alignment: .leading, spacing: 5) {
                Text("你好，我是驾考 AI 辅导助手")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)

                if vm.isLoading {
                    Text("正在作答…")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accent)
                        .transition(.opacity)
                } else {
                    Text(demoMode ? "端侧演示模式 · 全部本地作答" : "今天想练习哪一部分？")
                        .font(.system(size: 15))
                        .foregroundStyle(demoMode ? accent : .white.opacity(0.55))
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: vm.isLoading)
        }
        .padding(.bottom, 8)
        // 长按标题切换演示模式：没有设置页，也不为它单开入口。
        .onLongPressGesture {
            demoMode.toggle()
            DemoMode.forceLocal = demoMode
        }
        // 日志面板挂在这里而不是根视图：根上已经有一个题目卡 sheet。
        .sheet(isPresented: $showsLog) { LogSheet() }
    }

    // MARK: - 会话

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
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
                                .fill(message.role == .user ? accent.opacity(0.30) : surface)
                        }
                }

                // 引用元数据独立于模型正文；即使模型没有写 [1]，也要能查看原题。
                if message.role == .assistant, !message.content.isEmpty, !message.citations.isEmpty {
                    citationList(message.citations)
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
                    Label(message.errorReason ?? ChatFailureNotice.generic,
                          systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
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
        HStack(spacing: 8) {
            TextField("告诉我想练习的内容", text: $inputText, axis: .vertical)
                .focused($isInputFocused)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .tint(accent)
                .multilineTextAlignment(.leading)
                .lineLimit(1...4)
                .padding(.leading, 12)
                .padding(.vertical, 8)

            Button {
                submit()
            } label: {
                Image(systemName: vm.isLoading ? "pause.fill" : "arrow.right")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle().fill(
                            vm.isLoading || !inputText.isEmpty ? accent : accent.opacity(0.45)
                        )
                    )
            }
            .buttonStyle(.plain)
            .disabled(!vm.isLoading && inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(vm.isLoading ? "暂停生成" : "发送消息")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(surface, in: Capsule())
        .overlay(Capsule().stroke(stroke, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 18)
    }

    /// 发送输入框内容；输入法组词未上屏时直接清空会被系统回写，先结束编辑再补清一次。
    private func submit() {
        guard !vm.isLoading else {
            vm.pause()
            return
        }
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        vm.send(text: text)

        isInputFocused = false
        inputText = ""
        Task { @MainActor in
            if !inputText.isEmpty { inputText = "" }
        }
    }

    private func messageContent(_ message: ChatMessage) -> some View {
        Group {
            if message.role == .user {
                Text(message.content)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Markdown(QuestionCitationMarkdown.render(message.content, citations: message.citations))
                    .font(.body)
                    .markdownTheme(compactMarkdownTheme)
                    .markdownCodeSyntaxHighlighter(ChatCodeSyntaxHighlighter())
                    .background(Color.clear)
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "drivebuddy" else { return .systemAction }
                        guard let id = QuestionCitation.questionID(from: url),
                              let citation = message.citations.first(where: { $0.question.id == id }) else {
                            return .discarded
                        }
                        isInputFocused = false
                        selectedQuestion = citation.question
                        return .handled
                    })
            }
        }
    }

    private func citationList(_ citations: [QuestionCitation]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("参考题目")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(citations) { citation in
                Button {
                    isInputFocused = false
                    selectedQuestion = citation.question
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(citation.number)、")
                            .foregroundStyle(.white)
                        Text(citation.question.ask ?? "查看原题")
                            .foregroundStyle(.gray)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看参考题目 \(citation.number)：\(citation.question.ask ?? "")")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private var compactMarkdownTheme: Theme {
        Theme.gitHub
            // 普通正文、标题、引用：清除背景
            .text {
                ForegroundColor(.primary)
                BackgroundColor(.clear)
            }
            .link {
                ForegroundColor(Color(red: 0.48, green: 0.75, blue: 1.0))
                BackgroundColor(accent.opacity(0.18))
                FontWeight(.semibold)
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
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(stroke, lineWidth: 1))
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
