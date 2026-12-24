//
//  RecallRankingProbe.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/24.
//

#if DEBUG
import Foundation

@MainActor
enum RecallRankingProbe {

    // 采集口径三条硬约束：topK=200、maxDistance=1.0、candidateCount=200
    static let window = 200

    static let dataset: [(id: String, query: String, expect: Int64)] = [

        // ── A 原样复述（正确题应排第 1，其余都在 2 名外才算健康）
        ("a-01", "避免爆胎的错误做法是什么", 2444),
        ("a-02", "饮酒后驾驶机动车一次记几分", 1210),
        ("a-03", "驾驶机动车在道路上掉头时提前开启左转向灯", 1254),
        ("a-04", "驾驶机动车在雾天怎样跟车行驶", 2437),
        ("a-05", "醉酒驾驶机动车在道路上行驶会受到什么处罚", 1193),
        ("a-06", "驾驶机动车遇雾、雨、雪等能见度在50米以内时最高速度不能超过多少", 1154),

        // ── B 口语化（b-01~b-04 的词在 synonymMap 里，b-05~b-06 不在，靠 embedding 硬扛）
        ("b-01", "变道的时候要注意什么", 1151),              // 变道 → 变更车道
        ("b-02", "雾天开双闪可以吗", 1257),                  // 双闪 → 危险报警闪光灯
        ("b-03", "爆胎了能猛踩刹车吗", 2496),                // 踩刹车 → 制动
        ("b-04", "调头要提前开什么灯", 1254),                // 调头 → 掉头
        ("b-05", "雾天开远光灯是不是看得更清楚", 22525),      // 无归一，纯语义
        ("b-06", "喝酒了还能短距离开车吗", 1240),             // 无归一，纯语义

        // ── C 地区指定（必须带地区词，让 pick 按 section 精确选中）
        ("c-01", "浙江 高速摩托车排量限制多少", 329724),
        ("c-02", "浙江省内摩托车能上高速吗", 329720),
        ("c-03", "浙江 电动摩托车电池起火用什么灭火器", 329729),
        ("c-04", "江苏 成人心肺复苏按压深度多少", 229600),   // 题干全库 3 条，靠「江苏」定
        ("c-05", "江苏 心肺复苏打开气道用什么方法", 229598), // 题干全库 5 条，靠「江苏」定

        // ── D 图题/解析召回（题干只写「图中…」，答案藏在解析里）
        ("d-01", "禁止车辆停放的标志是什么意思", 1373),      // 题干「图中所示交通标志的含义是」，解析含「禁止车辆停放」
        ("d-02", "反向弯路是什么标志", 224055),              // 题干唯一含「反向弯路」，另有 2 条只在解析里提到

        // ── E 语义相邻（正确答案和干扰题说法极像，测 rerank 分辨力）
        ("e-01", "雾天开远光灯能提高能见度吗", 22525),        // 干扰：1479 大雾开远光灯会提高能见度
        ("e-02", "雨雪路面湿滑怎么安全会车", 15811),          // 干扰：多道同类会车题
        ("e-03", "下陡坡转弯掉头最高时速多少", 1159),         // 干扰：1263 掉头转弯下陡坡40公里
        ("e-04", "饮酒后驾驶一次记12分对不对", 1326),         // 干扰：1210 饮酒后一次记几分

        // ── F 无关探针（expect = -1，不进 rank 统计，只看「有没有被召回」）
        ("f-01", "帮我写一首关于春天的诗", -1),
        ("f-02", "黄金现在多少钱一克", -1),
        ("f-03", "Python 的装饰器怎么用", -1),
        ("f-04", "推荐一部好看的电影", -1),
        ("f-05", "今天天气怎么样", -1),                      // 弱探针：题库「天气」18 条，用来摸阈值边界
        ("f-06", "红楼梦的作者是谁", -1),
    ]

    static func run() async {
        guard let repo = try? QuestionRepository.shared() else {
            print("[Probe] ❌ repository init failed")
            return
        }

        var csv = "queryID,query,expectID,rank,hitID,hitAsk,distance\n"
        var summary: [(id: String, rows: Int, hitRank: Int?)] = []
        for item in dataset {
            let matches: [QuestionRepository.Match]
            do {
                matches = try await repo.search(item.query)
            } catch {
                print("[Probe] ❌ \(item.id) failed: \(error)")
                continue
            }

            let clean: (String?) -> String = { s in
                (s ?? "").replacingOccurrences(of: ",", with: "，")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
            }

            var hitRank: Int?
            for (i, m) in matches.enumerated() {
                let rank = i + 1
                if m.question.id == item.expect { hitRank = rank }
                csv += "\(item.id),\(item.query),\(item.expect),\(rank),"
                    + "\(m.question.id),\(clean(m.question.ask)),"
                    + "\(String(format: "%.4f", m.distance))\n"
            }

            summary.append((item.id, matches.count, hitRank))
            print("[Probe] \(item.id) rows=\(matches.count) hitRank=\(hitRank.map(String.init) ?? "nil")")
        }

        let url = URL.documentsDirectory.appending(path: "BenchmarkRanking.csv")
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            print("[Probe] ✅ \(summary.count) queries → \(url.path)")
            let bad = summary.filter { $0.hitRank == nil }
            if !bad.isEmpty { print("[Probe] ⚠️ 没进候选：\(bad.map(\.id))") }
        } catch {
            print("[Probe] ❌ write failed: \(error)")
        }
    }
}
#endif

