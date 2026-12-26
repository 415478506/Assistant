import Foundation

/// 从用户提问里识别地区，返回题库的 section。
nonisolated enum SectionMatcher {
    /// 题库没有省级 section 的地区，映射到题集完全相同的代表市。
    /// 河南 18 个地市各 147 题、内容一致，用省会郑州代表即可。
    private static let provinceAliases: [String: String] = [
        "河南": "郑州",
    ]

    /// 该省在题库里除省卷之外还单独成卷的下辖市，写 section_name 原文。
    ///
    /// 统计题量时必须把它们算进来：问「江苏省有多少条」的用户要的是他在江苏
    /// 能刷到的全部题，只回省卷那 40 条会让他以为题库就这么点。
    /// 注意这只影响统计口径，`resolve` 的行为不变 —— pick 仍然只认一个代表 section。
    private static let provinceMembers: [String: [String]] = [
        "江苏": ["南京市"],
    ]

    static func resolve(_ query: String, sections: [QuestionSection]) -> Int? {
        for (alias, city) in provinceAliases where query.contains(alias) {
            if let hit = sections.first(where: {
                ($0.sectionName ?? "").replacingOccurrences(of: "市", with: "") == city
            }) {
                debugLog("[RAG][Region] alias=\(alias) -> \(city), section=\(hit.section)")
                return hit.section
            }
        }

        // 长名优先：「南京市」先于「江苏」判断。
        let ordered = sections.sorted {
            ($0.sectionName ?? "").count > ($1.sectionName ?? "").count
        }
        for section in ordered {
            let key = normalized(section.sectionName)
            if !key.isEmpty, query.contains(key) {
                debugLog("[RAG][Region] matched=\(key), section=\(section.section)")
                return section.section
            }
        }
        debugLog("[RAG][Region] no match for query=\(String(reflecting: query))")
        return nil
    }

    /// 统计文案里的地区名：优先用用户自己说的名字。
    /// 河南在题库里是 18 个平级地市，resolve 会落到郑州，但回答不能改口成「郑州」。
    static func regionName(_ query: String, sections: [QuestionSection]) -> String? {
        for (alias, _) in provinceAliases where query.contains(alias) {
            return alias
        }
        guard let main = resolve(query, sections: sections) else { return nil }
        return sections.first { $0.section == main }?.sectionName
    }

    /// 统计口径专用：返回该地区在题库里的全部 section（本卷 + 下辖卷），本卷在前。
    /// `resolve` 只给 pick 挑一个代表，这里要给计数用全集。
    static func memberSections(_ query: String, sections: [QuestionSection]) -> [Int] {
        guard let main = resolve(query, sections: sections) else { return [] }
        let mainName = sections.first { $0.section == main }?.sectionName
        guard let members = provinceMembers[normalized(mainName)] else { return [main] }

        var result = [main]
        for section in sections where members.contains(section.sectionName ?? "") {
            if !result.contains(section.section) {
                result.append(section.section)
            }
        }
        return result
    }

    private static func normalized(_ name: String?) -> String {
        (name ?? "")
            .replacingOccurrences(of: "省", with: "")
            .replacingOccurrences(of: "市", with: "")
    }
}
