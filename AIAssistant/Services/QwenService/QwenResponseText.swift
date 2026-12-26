import Foundation

/// 将累计快照转换为正文增量；同一快照不会被重复显示。
nonisolated struct QwenResponseText {
    struct Repetition: Equatable, Sendable {
        let unitScalarCount: Int
        let repetitions: Int
        var repeatedScalarCount: Int { unitScalarCount * repetitions }
    }

    private var emitted: [Unicode.Scalar] = []
    private(set) var detectedRepetition: Repetition?

    mutating func append(snapshot: String) throws -> String? {
        let current = Array(snapshot.unicodeScalars)
        let common = zip(current, emitted).prefix { $0 == $1 }.count
        if common == current.count { return nil }
        guard common == emitted.count else { throw AIModelError.nonIncrementalResponse }
        detectedRepetition = Self.repetition(in: current)
        guard detectedRepetition == nil else { throw AIModelError.repetitiveResponse }
        let delta = String(String.UnicodeScalarView(current.dropFirst(emitted.count)))
        emitted = current
        return delta
    }

    /// 同一单元至少连续出现五次，且重复段至少 40 个 Unicode scalar 才中断。
    /// 保留长循环保护，同时允许短叠词；纯标点、空白和数字不在此规则内。
    private static func repetition(in text: [Unicode.Scalar]) -> Repetition? {
        let minimumRepetitions = 3
        let minimumSpan = 30
        let maxUnitLength = min(64, text.count / minimumRepetitions)
        guard maxUnitLength > 0 else { return nil }
        for length in 1...maxUnitLength {
            let repetitions = max(minimumRepetitions, (minimumSpan + length - 1) / length)
            let span = length * repetitions
            guard text.count >= span else { continue }
            let phrase = text.suffix(length)
            guard phrase.contains(where: { CharacterSet.letters.contains($0) }) else { continue }
            let start = text.count - span
            let unitStart = text.count - length
            if (0..<span).allSatisfy({ text[start + $0] == text[unitStart + $0 % length] }) {
                return Repetition(unitScalarCount: length, repetitions: repetitions)
            }
        }
        return nil
    }
}
