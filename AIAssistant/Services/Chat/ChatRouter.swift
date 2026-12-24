import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ChatRoute: Sendable, Equatable {
    case local
    case remote
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ChatThermalState: Sendable {
    case normal
    case hot

    static func current() -> Self {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal, .fair: .normal
        case .serious, .critical: .hot
        @unknown default: .hot
        }
    }
}

/// 端侧检索结果的置信度分层，决定这次请求该由端侧答还是升云。
///
/// 只看检索距离这一个信号。依据 29 条真机标注数据（23 条有答案 + 6 条无关探针）：
/// - 距离 ≤ 0.25：20 条命中正确题里 17 条落在这一档，端侧可直出，约 85% 覆盖。
/// - 0.25 ~ maxDistance：b-05(0.2685)、b-06(0.2970) 这类同义改写，端侧能答但依据偏弱。
/// - 检索返回空（全部超过 maxDistance）：题库里确实没有，端侧答不了。
///
/// 已知局限：f-06「红楼梦的作者是谁」距离 0.2891，比正确题 b-06 的 0.2970 还近，
/// 单靠距离无法把它判成超纲，它会落到 borderline 由端侧带降级提示作答。
/// 要分开这两者需要字面覆盖类信号（3-gram / LCS），当前实现不引入。
@available(iOS 27.0, macOS 27.0, *)
nonisolated enum RouteConfidence: Sendable, Equatable {
    /// 题库内高置信命中。
    case grounded
    /// 有命中但依据偏弱：可能是同义改写，也可能是邻近领域的噪音。
    case borderline
    /// 超纲：检索没有任何结果，题库里没有相关内容。
    case outOfDomain

    /// - parameter query: 用户原始输入，只用来判断「这句话本来该不该查题库」。
    static func assess(_ retrieval: QuestionRetrieval?, query: String) -> RouteConfidence {
        // 寒暄和元指令本来就不查题库（ChatRequestPolicy 已经拦过），
        // 这类输入由端侧一句话回应即可，不能因为「没检索到」被误判成超纲送去云端。
        guard ChatRequestPolicy.shouldRetrieve(for: query) else { return .grounded }

        guard let best = retrieval?.matches.first else {
            // 检索跑过但一条都没过 maxDistance，说明题库里确实没有。
            return .outOfDomain
        }

        return best.distance <= RAGConfiguration.highConfidenceDistance ? .grounded : .borderline
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatRouting: Sendable {
    func route(for request: StreamRequest, confidence: RouteConfidence) -> ChatRoute
}

/// 纯路由规则；温度来源可注入，测试无需依赖设备状态。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ChatRouter: ChatRouting {
    private let thermalState: @Sendable () -> ChatThermalState

    init(thermalState: @escaping @Sendable () -> ChatThermalState = { .current() }) {
        self.thermalState = thermalState
    }

    /// 路由只看「端侧这次答得靠不靠谱」，不做联网探测。
    /// 云端连不上由 ChatGenerator 回退本地，避免路由层持有第二份网络状态。
    func route(for request: StreamRequest, confidence: RouteConfidence) -> ChatRoute {
        switch confidence {
        case .grounded:
            // 题库内高置信命中，端侧直出，延迟最低。
            return .local

        case .borderline:
            // 有资料但依据偏弱：设备正常就让端侧先答，同时由提示词降级；
            // 只有发烫时才值得付出一次网络往返。
            guard thermalState() == .normal else { return .remote }
            return isComplex(request) ? .remote : .local

        case .outOfDomain:
            // 端侧检索不到任何资料，硬答只能编，直接升云用通用知识回答。
            return .remote
        }
    }

    private func isComplex(_ request: StreamRequest) -> Bool {
        guard let prompt = request.messages.last?.content.lowercased() else { return true }
        let historyLength = request.messages.dropLast().reduce(0) { $0 + $1.content.count }
        if prompt.count >= 300 || historyLength >= 6_000 || prompt.contains("```") {
            return true
        }
        let complexTerms = [
            "架构", "重构", "算法", "推导", "证明", "并发", "排查", "优化性能",
            "分步骤", "多步骤", "复杂", "architecture", "refactor", "debug", "algorithm"
        ]
        return complexTerms.contains { prompt.contains($0) }
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated extension StreamRequest {
    /// 在系统消息之后插入一条补充指令，用于让模型知道资料依据偏弱。
    func appendingSystemHint(_ hint: String) -> StreamRequest {
        var messages = self.messages
        let index = messages.lastIndex { $0.role == .system }
        messages.insert(.init(role: .system, content: hint), at: index.map { $0 + 1 } ?? 0)
        return StreamRequest(messages: messages)
    }
}
