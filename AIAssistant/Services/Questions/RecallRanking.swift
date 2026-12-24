import Foundation

/// 召回后处理：把片段命中按题聚合后，用查询里的证据词重排。
///
/// 背景：一道题的题干、解析、知识点各自成段向量化；题干片段含大量通用词，
/// 距离天然更近，但语义可能相反（"不能超越前车" vs "超过前车后并回"）。
/// 证据词常出现在解析/知识点里，纯按片段距离排序会把它压到 Top-K 之外。
/// 本层不依赖新模型：用查询 2-gram 在候选文本中的命中数做距离折扣。
nonisolated enum RecallRanking {
    struct Ranked<Element> {
        let element: Element
        /// 片段命中的原始距离，用于阈值过滤。
        let distance: Double
        /// 加上证据折扣后的排序距离，越小越靠前。
        let adjustedDistance: Double
        let evidenceBonus: Double
    }

    /// 距离折扣上限（余弦距离尺度）。过大容易把不相关题拉进候选。
    static let bonusCap = 0.16

    /// 按证据词命中重排；输入需已按 questionID 聚合为每题一条。
    /// `contextPenalty` 返回正值表示压低该条（如跨省噪音、图题），负值表示提权。
    static func rerank<Element>(
        _ elements: [Element],
        query: String,
        distance: (Element) -> Double,
        text: (Element) -> String,
        contextPenalty: ((Element) -> Double)? = nil
    ) -> [Ranked<Element>] {
        func plain(_ element: Element) -> Ranked<Element> {
            let d = distance(element)
            let p = contextPenalty?(element) ?? 0
            return Ranked(element: element, distance: d,
                          adjustedDistance: max(0, d + p), evidenceBonus: 0)
        }
        let terms = queryTerms(in: query)
        guard !terms.isEmpty, !elements.isEmpty else { return elements.map(plain) }

        let texts = elements.map(text)
        let n = Double(elements.count)
        // 只在当前候选集内统计文档频率，避免"驾驶""机动车"这类通用词主导权重。
        let weighted: [(term: String, weight: Double)] = terms.compactMap { term in
            let df = texts.filter { $0.contains(term) }.count
            guard df > 0 else { return nil }
            return (term, log(1 + n / Double(df)))
        }
        guard !weighted.isEmpty else { return elements.map(plain) }
        let totalWeight = weighted.reduce(0) { $0 + $1.weight }

        let ranked = elements.enumerated().map { index, element -> Ranked<Element> in
            let d = distance(element)
            let hit = weighted.reduce(0.0) { sum, pair in
                texts[index].contains(pair.term) ? sum + pair.weight : sum
            }
            let bonus = self.bonusCap * hit / totalWeight
            let penalty = contextPenalty?(element) ?? 0
            return Ranked(element: element, distance: d,
                          adjustedDistance: max(0, d - bonus + penalty),
                          evidenceBonus: bonus)
        }
        return ranked.sorted { $0.adjustedDistance < $1.adjustedDistance }
    }


    /// 提取查询里的候选证据词：连续汉字取 2-gram，连续字母数字整体保留。
    static func queryTerms(in query: String) -> [String] {
        var runs: [String] = []
        var hanzi = ""
        var alnum = ""

        func flushHanzi() {
            if hanzi.count >= 2 { runs.append(hanzi) }
            hanzi = ""
        }
        func flushAlnum() {
            if alnum.count >= 2 { runs.append(alnum) }
            alnum = ""
        }

        for scalar in query.unicodeScalars {
            if isHan(scalar) {
                flushAlnum()
                hanzi.unicodeScalars.append(scalar)
            } else if isAlnum(scalar) {
                flushHanzi()
                alnum.unicodeScalars.append(scalar)
            } else {
                flushHanzi()
                flushAlnum()
            }
        }
        flushHanzi()
        flushAlnum()

        var terms = Set<String>()
        for run in runs {
            guard let first = run.unicodeScalars.first else { continue }
            if isHan(first) {
                let chars = Array(run)
                if chars.count == 2 {
                    terms.insert(run)
                } else {
                    for i in 0..<(chars.count - 1) {
                        terms.insert(String(chars[i...i + 1]))
                    }
                }
            } else {
                terms.insert(run.lowercased())
            }
        }
        return Array(terms)
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3400...0x4DBF).contains(v)
            || (0x4E00...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func isAlnum(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v)
            || (0x41...0x5A).contains(v)
            || (0x61...0x7A).contains(v)
    }
}
