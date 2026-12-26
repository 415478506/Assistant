import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated enum ChatRoute: Sendable, Equatable {
    case local
    case remote
}

/// 演示模式：把整条链路强制留在端侧。
///
/// 只影响两处：路由不再升云、本地失败不再回退远程。
/// 检索、阈值、提示词、工具一律不动 —— 演示跑的必须是真实链路，不是另一套假逻辑。
///
/// 默认开启：云端后端尚未实现，`route=remote` 目前只会拿到一句失败提示，
/// 而超纲与口语问题都会被判到 remote，演示现场必翻车。
///
/// 只活在本进程，不落盘：演示前开关一次即可，不需要跨启动保持。
nonisolated enum DemoMode {
    nonisolated(unsafe) private static var value = true

    static var forceLocal: Bool {
        get { value }
        set { value = newValue }
    }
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
        guard let best = retrieval?.matches.first else {
            // 检索跑过但一条都没过 maxDistance，说明题库里确实没有。
            ChatTelemetry.shared.log("[RAG][Confidence] outOfDomain: no matches")
            return .outOfDomain
        }

        let confidence: RouteConfidence = best.distance <= RAGConfiguration.highConfidenceDistance
            ? .grounded : .borderline
        ChatTelemetry.shared.log("[RAG][Confidence] \(confidence): bestDistance=\(String(format: "%.4f", best.distance)), threshold=\(RAGConfiguration.highConfidenceDistance)")
        return confidence
    }
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatRouting: Sendable {
    func route(for request: StreamRequest, confidence: RouteConfidence) -> ChatRoute
}

/// 纯路由规则；温度与演示开关都可注入，测试无需依赖设备状态或全局开关。
@available(iOS 27.0, macOS 27.0, *)
nonisolated struct ChatRouter: ChatRouting {
    private let thermalState: @Sendable () -> ChatThermalState
    private let forceLocal: @Sendable () -> Bool

    init(thermalState: @escaping @Sendable () -> ChatThermalState = { .current() },
         forceLocal: @escaping @Sendable () -> Bool = { DemoMode.forceLocal }) {
        self.thermalState = thermalState
        self.forceLocal = forceLocal
    }

    /// 路由只看「端侧这次答得靠不靠谱」，不做联网探测。
    /// 云端连不上由 ChatGenerator 回退或报错，避免路由层持有第二份网络状态。
    func route(for request: StreamRequest, confidence: RouteConfidence) -> ChatRoute {
        // 演示模式：不论置信度多低都留在端侧。
        // 超纲问题由端侧模型用通用知识作答，比在面试现场弹一行 NSError 好。
        if forceLocal() {
            ChatTelemetry.shared.log("[RAG][Route] local: demo mode")
            return .local
        }
        switch confidence {
        case .grounded:
            // 题库内高置信命中，端侧直出，延迟最低。
            let state = thermalState()
            let route: ChatRoute = state == .normal ? .local : .remote
            ChatTelemetry.shared.log("[RAG][Route] \(route): confidence=grounded, thermalState=\(state)")
            return route
        case .borderline:
            // 有资料但依据偏弱；
            ChatTelemetry.shared.log("[RAG][Route] remote: confidence=borderline")
            return .remote
        case .outOfDomain:
            // 端侧检索不到任何资料，硬答只能编，直接升云用通用知识回答。
            ChatTelemetry.shared.log("[RAG][Route] remote: confidence=outOfDomain")
            return .remote
        }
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

    /// 换掉系统指令，用于工具路径：场景专用指令与通用助教指令并存时，
    /// 小模型只会执行靠前那份，规则互相打架。历史消息全部保留。
    func replacingSystemPrompt(_ prompt: String) -> StreamRequest {
        var messages = self.messages.filter { $0.role != .system }
        messages.insert(.init(role: .system, content: prompt), at: 0)
        return StreamRequest(messages: messages)
    }
}
