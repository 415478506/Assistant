import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 引用原题的练习卡片，标准答案与解析在提交后显示。
struct QuestionCardView: View {
    let question: Question
    @Environment(\.dismiss) private var dismiss
    @State private var answer = QuestionAnswerState()

    private let accent = Color(red: 0.25, green: 0.59, blue: 1.0)
    private let canvas = Color(red: 0.035, green: 0.055, blue: 0.09)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                Text(question.ask?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "暂无题干")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let source = question.cardImageSource {
                    QuestionCardImage(source: source)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .accessibilityLabel("题目配图")
                }

                VStack(spacing: 12) {
                    ForEach(question.options) { option in
                        optionRow(option)
                    }
                }

                if answer.isSubmitted {
                    feedback
                } else if !question.hasCheckableAnswer {
                    Text("这道题暂未提供标准答案")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.6))
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if answer.isSubmitted { answer.reset() }
                        else { answer.submit(for: question) }
                    }
                } label: {
                    Text(answer.isSubmitted ? "重新作答" : "提交答案")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(
                            LinearGradient(colors: [accent, Color(red: 0.10, green: 0.34, blue: 0.82)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: Capsule()
                        )
                        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                        .shadow(color: accent.opacity(0.35), radius: 12, y: 4)
                        .opacity(canSubmit ? 1 : 0.4)
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .accessibilityIdentifier("question.submit")
            }
            .padding(24)
            .background {
                RoundedRectangle(cornerRadius: 28)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.14, green: 0.19, blue: 0.25),
                                 Color(red: 0.055, green: 0.09, blue: 0.15)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(accent.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: accent.opacity(0.35), radius: 16)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 28)
        }
        .background(canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("question.card")
    }

    private var canSubmit: Bool {
        answer.isSubmitted || (!answer.selected.isEmpty && question.hasCheckableAnswer)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text(question.cardKindTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.04), in: Capsule())
                    .overlay(Capsule().stroke(accent.opacity(0.28), lineWidth: 1))
                if question.kind == .multipleChoice {
                    Text("可选择多个答案")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭题目")
        }
    }

    private func optionRow(_ option: Question.Option) -> some View {
        let selected = answer.selected.contains(option.letter)
        let correct = answer.isSubmitted && question.correctLetters.contains(option.letter)
        let wrong = answer.isSubmitted && selected && !correct
        let color: Color = correct ? .green : wrong ? .red : selected ? accent : .white.opacity(0.12)
        return Button {
            answer.select(option.letter, for: question)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(option.letter)
                    .font(.title3.weight(.bold))
                    .frame(minWidth: 20)
                Text(option.text)
                    .font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if correct || wrong || selected {
                    Image(systemName: correct ? "checkmark.circle.fill" : wrong ? "xmark.circle.fill" :
                        question.kind == .multipleChoice ? "checkmark.square.fill" : "checkmark.circle.fill")
                        .foregroundStyle(color)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(color.opacity(selected || correct || wrong ? 0.16 : 0.3),
                        in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(color, lineWidth: selected || correct || wrong ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(answer.isSubmitted)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("question.option.\(option.letter)")
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(answer.isCorrect(for: question) ? "回答正确" : "再记住这个知识点",
                  systemImage: answer.isCorrect(for: question) ? "checkmark.circle.fill" : "info.circle.fill")
                .font(.headline)
                .foregroundStyle(answer.isCorrect(for: question) ? .green : .orange)
            Text("正确答案：" + question.correctLetters.joined(separator: "、"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            if let explanation = question.explanation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !explanation.isEmpty {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("question.feedback")
    }
}

private struct QuestionCardImage: View {
    let source: QuestionImageSource

    var body: some View {
        Group {
            switch source {
            case let .embedded(data):
                if let image = decodedImage(data) {
                    image.resizable().scaledToFit()
                } else { unavailable }
            case let .remote(url):
                AsyncImage(url: url) { phase in
                    switch phase {
                    case let .success(image): image.resizable().scaledToFit()
                    case .failure: unavailable
                    case .empty:
                        ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 180)
                    @unknown default: unavailable
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.2))
    }

    private var unavailable: some View {
        Label("图片暂时无法显示", systemImage: "photo")
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.5))
            .frame(maxWidth: .infinity, minHeight: 140)
    }

    private func decodedImage(_ data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        nil
        #endif
    }
}
