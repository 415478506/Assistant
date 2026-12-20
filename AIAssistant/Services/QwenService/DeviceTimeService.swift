import Foundation

nonisolated struct DeviceTimeService {
    enum TimeError: LocalizedError {
        case invalidTimeZone(String)
        var errorDescription: String? {
            switch self {
            case .invalidTimeZone(let identifier): return "无效时区：\(identifier)"
            }
        }
    }

    func currentTime(in identifier: String, now: Date = Date()) throws -> String {
        let timeZone: TimeZone
        if identifier == "local" {
            timeZone = .current
        } else if let resolved = TimeZone(identifier: identifier) {
            timeZone = resolved
        } else {
            throw TimeError.invalidTimeZone(identifier)
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        let output = [
            "currentTime": formatter.string(from: now)
        ]
        return String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
    }
}
