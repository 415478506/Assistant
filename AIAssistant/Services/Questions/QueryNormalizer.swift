import Foundation

/// 领域口语归一：题库/驾考题术语固定，把用户口语映射为题库的规范表述。
/// 只在查询侧使用，不改题库文本，因此无需重建向量索引。
nonisolated struct QueryNormalizer {
    /// 口语 → 标准术语。标准术语需与题库表述一致（如"制动"而非"刹车"）。
    private static let synonymMap: [String: String] = [
        "左拐": "左转",
        "右拐": "右转",
        "刹车": "制动",
        "踩刹车": "制动",
        "鸣笛": "鸣喇叭",
        "双闪": "危险报警闪光灯",
        "调头": "掉头",
    ]

    static func normalize(_ input: String) -> String {
        var result = input
        // 按长匹配优先，避免短词先替换打断长词（"踩刹车"要先于"刹车"）。
        let sortedKeys = synonymMap.keys.sorted { $0.count > $1.count }
        for phrase in sortedKeys {
            guard let standard = synonymMap[phrase] else { continue }
            result = result.replacingOccurrences(of: phrase, with: standard)
        }
        debugLog("[RAG][术语归一] input=\(String(reflecting: input)), output=\(String(reflecting: result)), changed=\(result != input)")
        return result
    }
}
