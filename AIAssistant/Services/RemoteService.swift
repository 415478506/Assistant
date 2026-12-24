//
//  Service.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/18.
//

import Foundation

actor RemoteService {
    
    let url = URL(string: "http://192.168.3.33:8001/api/chat/stream")!
    
    func streamChat(request: StreamRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await produceStream(request: request, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    private func produceStream(
        request: StreamRequest,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async {
        var hasContent = false
        var lastEventID: String?
        var retryDelay: Duration?
        let maxAttempts = 3

        for attempt in 0..<maxAttempts {
            do {
                try await readStream(request: request, lastEventID: lastEventID) { event in
                    if let delay = event.retryDelay { retryDelay = delay }
                    guard let payload = event.data else { return }
                    if let content = self.parseDeltaContent(from: payload)?.choices.first?.delta.content,
                       !content.isEmpty {
                        hasContent = true
                        // 正文事件没有编号时，无法安全确定重放位置。
                        lastEventID = event.id.flatMap { $0.isEmpty ? nil : $0 }
                    } else if let id = event.id {
                        lastEventID = id.isEmpty ? nil : id
                    }
                    continuation.yield(payload)
                }
                guard hasContent else { throw ChatStreamError.emptyResponse }
                continuation.finish()
                return
            } catch {
                if error is CancellationError || Task.isCancelled {
                    continuation.finish()
                    return
                }
                guard (!hasContent || lastEventID != nil),
                      attempt + 1 < maxAttempts, Self.isRetryable(error) else {
                    continuation.finish(throwing: error)
                    return
                }
                do {
                    try await Task.sleep(for: retryDelay ?? .milliseconds(300 * (1 << attempt)))
                } catch {
                    continuation.finish()
                    return
                }
            }
        }
    }

    private func readStream(request: StreamRequest, lastEventID: String?, onEvent: (SSEEvent) -> Void) async throws {
        let urlRequest = try makeRequest(request: request, lastEventID: lastEventID)
        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        try Task.checkCancellation()
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw ChatStreamError.invalidResponse(statusCode: (response as? HTTPURLResponse)?.statusCode)
        }

        var buffer = Data()
        var finished = false
        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            while let event = takeEvent(from: &buffer) {
                guard let parsed = parseEvent(event) else { continue }
                guard let data = parsed.data else {
                    onEvent(parsed)
                    continue
                }
                if parsed.type == "error" { throw ChatStreamError.serverEvent(data) }
                if parsed.type == "done" || data == "[DONE]" { return }
                onEvent(parsed)
                if parseDeltaContent(from: data)?.choices.first?.finishReason != nil {
                    finished = true
                }
            }
        }
        if !finished { throw ChatStreamError.unexpectedEnd }
    }

    private func makeRequest(request: StreamRequest, lastEventID: String?) throws -> URLRequest {
        var urlRequest = URLRequest(url: url)
        urlRequest.timeoutInterval = 30 // 秒；控制请求等待超时，不是整个流的总时长。
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let lastEventID {
            urlRequest.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        }
        urlRequest.httpBody = try JSONEncoder().encode(request)
        return urlRequest
    }

    private func takeEvent(from buffer: inout Data) -> Data? {
        guard let range = buffer.range(of: Data("\r\n\r\n".utf8))
            ?? buffer.range(of: Data("\n\n".utf8)) else { return nil }
        let event = Data(buffer[..<range.lowerBound])
        buffer = Data(buffer[range.upperBound...])
        return event
    }

    private struct SSEEvent {
        var id: String?
        var type = "message"
        var data: String?
        var retryDelay: Duration?
    }

    private func parseEvent(_ event: Data) -> SSEEvent? {
        guard let text = String(data: event, encoding: .utf8) else { return nil }
        var id: String?
        var type = "message"
        var dataLines: [String] = []
        var retryDelay: Duration?
        for line in text.components(separatedBy: "\n") {
            let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
            guard !line.hasPrefix(":"), let colon = line.firstIndex(of: ":") else { continue }
            let field = String(line[..<colon])
            var value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
            switch field {
            case "id" where !value.contains("\0"): id = value
            case "event": type = value
            case "data": dataLines.append(value)
            case "retry" where !value.isEmpty && value.utf8.allSatisfy({ (48...57).contains($0) }):
                if let milliseconds = Int64(value) {
                    retryDelay = .milliseconds(milliseconds)
                }
            default: continue
            }
        }
        guard !dataLines.isEmpty || retryDelay != nil else { return nil }
        return SSEEvent(
            id: id,
            type: type,
            data: dataLines.isEmpty ? nil : dataLines.joined(separator: "\n"),
            retryDelay: retryDelay
        )
    }

    private static func isRetryable(_ error: Error) -> Bool {
        if let streamError = error as? ChatStreamError {
            switch streamError {
            case .emptyResponse: return true
            case .unexpectedEnd: return true
            case .serverEvent: return false
            case .invalidResponse(let status?): return status == 429 || (500...599).contains(status)
            case .invalidResponse(nil): return false
            }
        }
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost:
            return true
        default:
            return false
        }
    }
    
    func parseDeltaContent(from payload: String) -> StreamResponse? {
        guard let data = payload.data(using: .utf8) else {
            return nil
        }
        do {
            let decoded = try JSONDecoder().decode(StreamResponse.self, from: data)
            return decoded
        } catch {
            debugLog("[Remote] response decode failed: \(error)")
            return nil
        }
    }
}

enum ChatStreamError: LocalizedError {
    case invalidResponse(statusCode: Int?)
    case emptyResponse
    case unexpectedEnd
    case serverEvent(String)

    var errorDescription: String? {
        switch self {
        case .serverEvent(let reason):
            return reason
        case .unexpectedEnd:
            return "回复流提前中断"
        case .emptyResponse:
            return "服务端未返回正文"
        case .invalidResponse(let statusCode):
            if let statusCode {
                return "服务器返回 HTTP \(statusCode)"
            }
            return "服务器返回了无效响应"
        }
    }

    var typeName: String {
        switch self {
        case .invalidResponse: return "invalid_response"
        case .emptyResponse: return "empty_response"
        case .unexpectedEnd: return "unexpected_end"
        case .serverEvent: return "server_event"
        }
    }
}
