//
//  SectionMatcher.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/23.
//

import Foundation

/// 从用户提问里识别地区，返回题库的 section。
nonisolated enum SectionMatcher {
    /// 题库没有省级 section 的地区，映射到题集完全相同的代表市。
    /// 河南 18 个地市各 147 题、内容一致，用省会郑州代表即可。
    private static let provinceAliases: [String: String] = [
        "河南": "郑州",
    ]

    static func resolve(_ query: String, sections: [QuestionSection]) -> Int? {
        for (alias, city) in provinceAliases where query.contains(alias) {
            if let hit = sections.first(where: {
                ($0.sectionName ?? "").replacingOccurrences(of: "市", with: "") == city
            }) {
                return hit.section
            }
        }

        // 长名优先：「南京市」先于「江苏」判断。
        let ordered = sections.sorted {
            ($0.sectionName ?? "").count > ($1.sectionName ?? "").count
        }
        for section in ordered {
            let key = (section.sectionName ?? "")
                .replacingOccurrences(of: "省", with: "")
                .replacingOccurrences(of: "市", with: "")
            if !key.isEmpty, query.contains(key) {
                return section.section
            }
        }
        return nil
    }
}

