import Foundation

/// 唯一的日志出口：控制台、本地文件、App 内「本次链路日志」听同一份内容。
/// 任何一条只落其中一处，都会让三处对不上；需要控制台看不到的内容就不该记。
nonisolated func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    let text = message()
    Swift.print(text)
    LocalLog.shared.append(text)
    #endif
}

/// 把 debugLog 落到本地文件，同时按「一轮问答」在内存里留一份。
///
/// 为什么两处都留：文件是全量、可导出，但一次演示有几十行，在手机上翻不到本次那几条；
/// 内存只保留当前这一轮，按钮点开就是刚才那次请求的完整链路。
/// 文件与面板都按 `──── begin 时间 ────` 分段，控制台也打印同一条分隔线。
///
/// 只在 Debug 构建真正收到日志（debugLog 本身是 #if DEBUG），
/// 所以 Release 包里既没有文件 IO，也不会泄漏提示词。
nonisolated final class LocalLog: @unchecked Sendable {
    static let shared = LocalLog()

    /// 一轮最多留这么多行。题库提示词被 QuestionChatPrompt 硬限在 6000 字符内，
    /// 正常一轮远到不了，这条只是防止异常长输出把面板撑爆。
    private static let maxTurnLines = 400
    /// 面板渲染上限，同样是兜底。正常一轮（含提示词全文）不到 2 万字符。
    private static let maxTurnChars = 40_000
    /// 面板读整份文件时最多显示这么多字符：演示里要看连续几轮，但不必把 2MB 全画出来。
    private static let maxPanelChars = 60_000
    /// 单次运行内文件写到 2MB 就从头写，演示不需要历史归档。
    private static let maxFileBytes = 2 * 1024 * 1024

    private let lock = NSLock()
    private var turnLines: [String] = []
    private var turnTruncated = false
    private var handle: FileHandle?
    private var written = 0

    var fileURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("aiassistant.log")
    }

    /// 新一轮开始：清掉上一轮，文件里留一条分段线。
    func beginTurn() {
        lock.lock()
        turnLines.removeAll(keepingCapacity: true)
        turnTruncated = false
        lock.unlock()
        let separator = "──── begin \(Self.stamp()) ────"
        #if DEBUG
        // 分隔线也要打到控制台，否则控制台和文件对不上轮次。
        Swift.print(separator)
        #endif
        append(separator)
    }

    /// 当前这一轮的日志，供界面直接显示。
    var currentTurnText: String {
        lock.lock()
        defer { lock.unlock() }
        guard !turnLines.isEmpty else { return "本次还没有日志，先问一句再看。" }
        let joined = turnLines.joined(separator: "\n")
        guard joined.count > Self.maxTurnChars else { return joined }
        return String(joined.prefix(Self.maxTurnChars)) + "\n…（面板已截断，完整内容见导出文件）"
    }

    /// 面板直接看整份文件：跨轮、跨启动都在。
    /// 只保留「本轮」在演示里不够用——追问是连着问的（浙江呢→江苏呢→苏州呢），
    /// 只看最后一轮就看不到前面的改写、地区匹配和被拒的那次。
    /// 文件读不到时退回内存快照，面板不会空着。
    var fullText: String {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return currentTurnText
        }
        let text = String(decoding: data, as: UTF8.self)
        guard text.count > Self.maxPanelChars else { return text }
        return "…（只显示最后 \(Self.maxPanelChars) 字，完整内容请导出）\n"
            + String(text.suffix(Self.maxPanelChars))
    }

    /// 清空面板与日志文件：演示前把上一场的痕迹抹掉。
    /// 日志本身可再生成，所以不做二次确认。
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        turnLines.removeAll(keepingCapacity: true)
        turnTruncated = false
        if handle == nil { handle = Self.open(fileURL) }
        guard let handle = handle else { return }
        // truncate 只改长度，文件偏移还停在上次写到的位置，
        // 不 seek 回 0 的话后续写入会在前面补一段空白。
        try? handle.truncate(atOffset: 0)
        try? handle.seek(toOffset: 0)
        written = 0
    }

    func append(_ line: String) {
        lock.lock()
        if turnLines.count < Self.maxTurnLines {
            turnLines.append(line)
        } else if !turnTruncated {
            turnTruncated = true
            turnLines.append("…（本轮超过 \(Self.maxTurnLines) 行，完整内容见导出文件）")
        }
        lock.unlock()
        write(line)
    }

    // MARK: - 文件

    private func write(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        if handle == nil { handle = Self.open(fileURL) }
        guard let handle = handle else { return }

        let data = Data((line + "\n").utf8)
        // write(contentsOf:) 是新 SDK 的 throwing 版本；失败不重试，日志不该影响对话。
        try? handle.write(contentsOf: data)
        written += data.count
        if written > Self.maxFileBytes {
            // truncate 只改长度，偏移还停在原处：不 seek 回 0，
            // 后续写入会在文件开头补出一大段空洞，导出的日志前面全是空白。
            try? handle.truncate(atOffset: 0)
            try? handle.seek(toOffset: 0)
            written = 0
        }
    }

    private static func open(_ url: URL) -> FileHandle? {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            manager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }
}
