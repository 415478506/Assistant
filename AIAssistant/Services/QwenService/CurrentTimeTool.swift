import Foundation
import FoundationModels

/// 真实、只读的工具示例；业务工具采用相同的 Tool 协议注册。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct CurrentTimeTool: Tool {
    let name = "get_current_time"
    let description = "读取设备当前日期和时间。用户询问现在几点、今天日期、某个时区当前时间时调用。"

    @Generable
    struct Arguments {
        @Guide(description: "IANA 时区名称；上海或北京时间用 Asia/Shanghai；UTC 用 UTC；未指定时区时传 local")
        var timeZoneIdentifier: String
    }

    func call(arguments: Arguments) async throws -> String {
        try Task.checkCancellation()
        debugLog("[Tool] get_current_time started, timeZone=\(arguments.timeZoneIdentifier)")
        let result = try DeviceTimeService().currentTime(in: arguments.timeZoneIdentifier)
        try Task.checkCancellation()
        debugLog("[Tool] get_current_time completed")
        return result
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension CurrentTimeTool: ToolInvocationPolicy {
    nonisolated func requiresInvocation(for prompt: String) -> Bool {
        let text = prompt.lowercased().filter { !$0.isWhitespace }
        let excluded = ["昨天", "明天", "历史", "换算", "转换", "翻译", "怎么说", "是什么", "区别"]
        guard !excluded.contains(where: text.contains) else { return false }
        return ["几点", "当前时间", "现在时间", "现在的时间", "今天几号", "今天是几号", "今天日期", "今天的日期", "今天星期几", "今天是星期几", "whattimeisit", "currenttime"].contains(where: text.contains)
    }
}
