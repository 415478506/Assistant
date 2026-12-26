import Combine
import Foundation

@available(iOS 27.0, *)
@MainActor
class AssistantVM: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isLoading = false

    private let serverManager = ServerManager.live()
    private var streamTask: Task<Void, Never>?
    private var activeMessageID: UUID?

    func send(text: String) {
        // 一轮的边界在这里划：下面的日志（含 ServerManager 里的）都归本轮面板。
        LocalLog.shared.beginTurn()
        debugLog("[RAG][Input] raw=\(String(reflecting: text))")
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        debugLog("[RAG][Input] trimmed=\(String(reflecting: text))")
        guard !text.isEmpty, !isLoading else {
            debugLog("[RAG][Input] skip: empty=\(text.isEmpty), isLoading=\(isLoading)")
            return
        }

        let requestHistory = ConversationHistory.completedMessages(from: messages)
        let messagesForRequest = [ChatCompletionMessage(role: .system, content: DrivePrompt.tutor)]
            + requestHistory + [ChatCompletionMessage(role: .user, content: text)]
        let request = StreamRequest(messages: messagesForRequest)

        messages.append(ChatMessage(role: .user, content: text))
        let reply = ChatMessage(role: .assistant, content: "", status: .streaming)
        messages.append(reply)
        let id = reply.id
        activeMessageID = id
        isLoading = true

        streamTask = Task { [weak self] in
            guard let self else { return }
            let stream = await serverManager.streamChat(request: request)
            var pending = ""
            var lastPublish = ContinuousClock.now
            var published = false
            do {
                for try await event in stream {
                    try Task.checkCancellation()
                    guard activeMessageID == id else { throw CancellationError() }
                    if case let .citations(citations) = event {
                        updateMessage(id: id) { $0.citations = citations }
                        continue
                    }
                    guard case let .text(delta) = event else { continue }
                    pending += delta
                    let now = ContinuousClock.now
                    if !published || lastPublish.duration(to: now) >= .milliseconds(30) {
                        appendPendingContent(pending, to: id)
                        pending = ""
                        lastPublish = now
                        published = true
                    }
                }
                try Task.checkCancellation()
                appendPendingContent(pending, to: id)
                finishReply(id: id, status: .completed)
            } catch {
                appendPendingContent(pending, to: id)
                if Task.isCancelled || error is CancellationError {
                    finishReply(id: id, status: .paused)
                } else {
                    finishReply(id: id, status: .failed, error: error)
                }
            }
        }
    }

    func pause() {
        if let id = activeMessageID {
            updateMessage(id: id) { $0.status = .paused }
        }
        activeMessageID = nil
        streamTask?.cancel()
        streamTask = nil
        isLoading = false
    }

    private func finishReply(id: UUID, status: ChatMessageStatus, error: Error? = nil) {
        guard activeMessageID == id else { return }
        // 原始错误只进日志：界面永远只出现一句中文，不出现 NSError 域和状态码。
        if let error {
            debugLog("[Chat][Failure] \(String(reflecting: type(of: error))): \(error)")
        }
        updateMessage(id: id) {
            $0.status = status
            if let error { $0.errorReason = ChatFailureNotice.message(for: error) }
        }
        activeMessageID = nil
        streamTask = nil
        isLoading = false
    }

    private func updateMessage(id: UUID, _ update: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        update(&messages[index])
    }

    private func appendPendingContent(_ content: String, to id: UUID) {
        guard !content.isEmpty else { return }
        updateMessage(id: id) { $0.content += content }
    }
}
