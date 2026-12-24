/// 题库召回参数集中配置。聊天提示词最多使用 5 条资料，库接口默认返回 20 条。
nonisolated enum RAGConfiguration {
    // MARK: - 检索

    /// 最终进入 prompt 的题目数。
    /// 依据 29 条标定集：22/23 的命中题落在前 5 名内，最差排名 rank4。
    static let topK = 5

    /// 单条资料的可用上限。
    /// 依据 bge-small-zh-v1.5 实测（29 条标注集）：
    /// - 命中题最远 0.3046（b-03 爆胎急刹）
    /// - 无关探针最近 0.5288（f-05 今天天气）
    /// 两者间隙 0.2242，取 0.40 使命中侧留 0.10 余量、探针侧留 0.13 余量。
    /// 改 embedding 或改切片算法后必须重测，此值不可跨模型沿用。
    static let maxDistance: Double = 0.40

    /// 向量召回窗口，需大于 topK 数倍，给 rerank 留挑选空间。
    /// 依据：最差命中的排名是 rank4，取 20 留 5 倍余量。
    static let candidateCount = 20

    // MARK: - 端云路由阈值
    //
    // 与 maxDistance 分工不同：
    // - maxDistance 决定「这条资料要不要用」（低于它才进候选）
    // - highConfidenceDistance 决定「这次请求由端侧直出还是升云校验」
    //
    // 依据 29 条标定集（23 条有答案 + 6 条无关探针，bge-small-zh-v1.5）：
    // - ≤ 0.25 时，23 条里有 20 条落在这一档，端侧可直出约 87%
    // - 命中题距离中位数 0.1548，最远 0.3046
    // - 超出的 3 条走 localThenVerify：端侧先答，后台校验兜底
    static let highConfidenceDistance: Double = 0.25

}
