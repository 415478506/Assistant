import Foundation

/// 追问改写：把指代性短句补成自足的问句，供检索与生成共用。
/// 只改查询文本，不改题库、不重建索引、不重放历史（避免旧答案污染与 token 膨胀）。
nonisolated enum QueryComposer {
    /// 承接上一轮的信号词。刻意不收「这个 / 那个」：
    /// 题库里「这个标志是何含义」本身就是完整题干，收了会被误判成追问。
    private static let pronouns = [
        "那", "还有", "它", "上面", "刚才", "前面", "这种", "这类", "呢",
    ]

    /// 剥掉承接词后仍含疑问点，说明它本身是个完整问题，不该拼锚点。
    private static let questionMarkers = [
        "怎么办", "怎么", "怎样", "如何", "多少", "什么", "为什么",
        "哪些", "哪个", "哪条", "哪种", "吗", "是否", "能不能", "可不可以",
    ]
    
    /// 超过这个长度一般认为自带完整语义，不再拼接。
    static let maxFollowUpLength = 12

    /// 句首命中这些时按完整问题处理，避免标志题被拼上无关上文。
    private static let standalonePrefixes = ["那个标志", "这个标志", "哪个标志"]

    /// - Parameters:
    ///   - history: 之前的用户提问，按时间正序。
    ///   - current: 本轮原始输入。
    ///   - sections: 题库地区表，用于识别本轮是否换了地区；为空时退化为纯拼接。
    /// - Returns: 追问时返回改写后的问句，否则原样返回。
    static func compose(history: [String], current: String, sections: [QuestionSection] = []) -> String {
        let result = composeValue(history: history, current: current, sections: sections)
        debugLog("[RAG][FollowUp] history=\(history.count), input=\(String(reflecting: current)), output=\(String(reflecting: result)), changed=\(result != current)")
        return result
    }

    private static func composeValue(history: [String], current: String, sections: [QuestionSection]) -> String {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFollowUpLength else { return trimmed }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return trimmed }
        guard pronouns.contains(where: { trimmed.contains($0) }) else { return trimmed }
        
        guard !isStandaloneQuestion(trimmed) else { return trimmed }
        
        // 跨过中间的追问，回找最近一条能独立成立的提问作锚点。
        guard let anchor = history.last(where: isSelfContained) else { return trimmed }
        // 锚点已经包含本次输入（重复发送）时不再拼接。
        guard !anchor.contains(trimmed) else { return anchor }

        // 追问换了地区时必须做槽位替换，不能把两个地区拼在一句里。
        // 「浙江省摩托车排量大可以上高速吗」+「上海呢」应该是
        // 「上海摩托车排量大可以上高速吗」。
        // 拼成「浙江…… 上海呢」会有两个后果：向量语义重心仍压在浙江；
        // SectionMatcher 对这句话浙江和上海都能命中，取谁全看排序，结果不稳定。
        //
        // 只在「本轮除了地区没有别的实词」时才替换。「上海的摩托车牌照呢」这种
        // 换了地区又换了话题的，仍然走拼接，否则会丢掉牌照这层新语义。
        if let newRegion = regionFragment(in: trimmed, sections: sections),
           !hasExtraContent(trimmed, region: newRegion) {
            guard let oldRegion = regionFragment(in: anchor, sections: sections) else {
                // 锚点没提地区，把本轮地区补到句首。
                return newRegion + anchor
            }
            guard oldRegion != newRegion else { return anchor }
            return anchor.replacingOccurrences(of: oldRegion, with: newRegion)
        }

        // 换地区但题库没这个卷（只有 28 个 section，苏州就没有）：
        // 拼成「浙江省… 苏州呢」会让 SectionMatcher 命中浙江，
        // 用户问苏州却拿到浙江的法规——比答不出来严重得多。
        // 只留本轮的地区词让它自己去检索，距离偏高就走超纲兜底。
        if regionFragment(in: trimmed, sections: sections) == nil,
           let fragment = placeWord(in: trimmed),
           regionFragment(in: anchor, sections: sections) != nil {
            return fragment
        }
        
        return anchor + " " + trimmed
    }
    
    /// 「苏州呢」剥掉承接词和标点后剩下的实词：「苏州」。
    /// 只认 2~4 个汉字、且不含疑问词，避免把「换个问法」也当成地名。
    private static func placeWord(in text: String) -> String? {
        var rest = text
        for pronoun in pronouns {
            rest = rest.replacingOccurrences(of: pronoun, with: "")
        }
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters)
        guard (2...4).contains(rest.count),
              rest.allSatisfy({ $0.isLetter }),
              !questionMarkers.contains(where: { rest.contains($0) }) else { return nil }
        return rest
    }


    /// 一句话能否独立成立：够长、或不含承接信号词。
    private static func isSelfContained(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard trimmed.count <= maxFollowUpLength else { return true }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return true }
        return !pronouns.contains(where: { trimmed.contains($0) })
    }

    /// 看起来是追问、但历史里找不到锚点：此时不该检索。
    static func hasUnresolvedReference(history: [String], current: String) -> Bool {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxFollowUpLength else { return false }
        guard !standalonePrefixes.contains(where: { trimmed.hasPrefix($0) }) else { return false }
        guard pronouns.contains(where: { trimmed.contains($0) }) else { return false }
        return !history.contains(where: isSelfContained)
    }

    // MARK: - 地区片段

    /// 本轮除了地区之外是否还带了新内容。
    /// 「上海呢」剥掉地区与承接词后什么都不剩，说明是纯粹换地区问同一件事；
    /// 「上海的摩托车牌照呢」还剩「的摩托车牌照」，是新话题，不能替换掉锚点。
    private static func hasExtraContent(_ text: String, region: String) -> Bool {
        var rest = text.replacingOccurrences(of: region, with: "")
        for pronoun in pronouns {
            rest = rest.replacingOccurrences(of: pronoun, with: "")
        }
        let cleaned = rest
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters)
        return cleaned.count >= 2
    }

    /// 文本里第一个出现的地区片段，连同紧跟的「省 / 市」一起取。
    /// 「浙江省摩托车…」取到「浙江省」，「上海呢」取到「上海」，
    /// 这样替换后正好得到「上海摩托车…」，不会出现「上海省」这种拼接残渣。
    private static func regionFragment(in text: String, sections: [QuestionSection]) -> String? {
        for key in regionKeys(sections) {
            guard let range = text.range(of: key) else { continue }
            var fragment = key
            let rest = text[range.upperBound...]
            if rest.hasPrefix("省") || rest.hasPrefix("市") {
                fragment += String(rest.prefix(1))
            }
            return fragment
        }
        return nil
    }

    /// 地区名去掉行政区后缀后按长度降序，保证「三门峡」先于「三门」这类包含关系。
    /// 「河南」在题库里是 18 个平级地市，也要作为可识别的地名参与替换。
    private static func regionKeys(_ sections: [QuestionSection]) -> [String] {
        var keys: Set<String> = ["河南"]
        for section in sections {
            let key = (section.sectionName ?? "")
                .replacingOccurrences(of: "省", with: "")
                .replacingOccurrences(of: "市", with: "")
            if !key.isEmpty { keys.insert(key) }
        }
        return keys.sorted { $0.count > $1.count }
    }
    
    /// 剥掉承接词后，既含疑问点、疑问点之外又有实词，才算独立问题。
    /// 「那爆胎怎么办」→「爆胎怎么办」→ 剩「爆胎」→ 独立
    /// 「那怎么办」   →「怎么办」    → 剩空     → 纯虚指，仍需锚点
    /// 「那急弯路呢」  →「急弯路」    → 无疑问点 → 槽位片段，仍需锚点
    private static func isStandaloneQuestion(_ text: String) -> Bool {
        var stripped = text
        for follower in pronouns {
            stripped = stripped.replacingOccurrences(of: follower, with: "")
        }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let marker = questionMarkers.first(where: { stripped.contains($0) }) else {
            return false
        }
        let residue = stripped.replacingOccurrences(of: marker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return residue.count >= 2
    }

}
