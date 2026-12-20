import Combine
import Foundation

@available(iOS 27.0, *)
@MainActor
class AssistantVM: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isLoading = false
    @Published var isPreparingModel = false

    private let serverManager = ServerManager()
    private var streamTask: Task<Void, Never>?
    private var activeMessageID: UUID?

    func prepareModel() async {
        guard !isPreparingModel else { return }
        isPreparingModel = true
        defer { isPreparingModel = false }
        await serverManager.prewarm()
    }

    func send(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isLoading else { return }

        let history = messages.filter { message in
            !message.content.isEmpty &&
                (message.status == .completed || message.status == .paused)
        }
        let requestHistory = history.map {
            ChatCompletionMessage(role: $0.role, content: $0.content)
        }
        let messagesForRequest = [ChatCompletionMessage(role: .system, content: ServerManager.systemPrompt)]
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
                for try await delta in stream {
                    try Task.checkCancellation()
                    guard activeMessageID == id else { throw CancellationError() }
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
        updateMessage(id: id) {
            $0.status = status
            if let error {
                $0.errorType = String(reflecting: type(of: error))
                $0.errorReason = error.localizedDescription
            }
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
