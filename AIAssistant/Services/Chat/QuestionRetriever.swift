import Foundation

@available(iOS 27.0, macOS 27.0, *)
nonisolated struct QuestionRetrieval: Sendable {
    let query: String
    let matches: [QuestionRepository.Match]
}

@available(iOS 27.0, macOS 27.0, *)
nonisolated protocol ChatRetrieving: Sendable {
    func retrieve(for request: StreamRequest) async -> QuestionRetrieval?

    /// 题库统计类提问直接给出确定性答案；返回 nil 表示这不是统计类提问。
    func questionBankAnswer(for request: StreamRequest) async -> String?

}

/// 只负责判断是否检索、改写追问和召回题目；不拼装给模型的提示词。
@available(iOS 27.0, macOS 27.0, *)
actor QuestionRetriever: ChatRetrieving {
    private let isPrewarmed: @Sendable () async -> Bool
    private let repositoryFactory: @Sendable () async throws -> QuestionRepository
    private let telemetry = ChatTelemetry.shared
    private var questions: QuestionRepository?

    init(
        isPrewarmed: @escaping @Sendable () async -> Bool,
        repositoryFactory: @escaping @Sendable () async throws -> QuestionRepository
    ) {
        self.isPrewarmed = isPrewarmed
        self.repositoryFactory = repositoryFactory
    }

    func retrieve(for request: StreamRequest) async -> QuestionRetrieval? {
        let query = request.messages.last?.content ?? ""
        telemetry.log("[RAG][Retrieve] begin query=\(String(reflecting: query))")
        guard ChatRequestPolicy.shouldRetrieve(for: query) else {
            telemetry.log("[RAG][Retrieve] skip: policy rejected")
            return nil
        }

        // 改后：只记一句，照常检索。真正的等待发生在生成阶段，
        // loadCoreAIModel 会 await 同一个加载任务，不会重复加载。
        if await isPrewarmed() == false {
            telemetry.log("[RAG][Retrieve] model not prewarmed: retrieve anyway, generation will wait")
        }
        
        guard let repository = await repository() else {
            telemetry.log("[RAG][Retrieve] skip: question/vector repository unavailable")
            return nil
        }
        let indexed: Int
        do {
            indexed = try await repository.indexedQuestionCount()
        } catch {
            telemetry.log("[RAG][Retrieve] skip: index count failed \(error)")
            return nil
        }
        guard indexed > 0 else {
            telemetry.log("[RAG][Retrieve] skip: vector index empty")
            return nil
        }

        let historyQueries = request.messages.dropLast()
            .filter { $0.role == .user }
            .map(\.content)
 
        guard !QueryComposer.hasUnresolvedReference(history: historyQueries, current: query) else {
            telemetry.log("[RAG][Retrieve] skip: unresolved reference, use ordinary request with history")
            return nil
        }

        // 补全追问的主题；原始聊天记录不修改。
        let sections = (try? repository.sections()) ?? []
        let retrievalQuery = QueryComposer.compose(history: historyQueries, current: query, sections: sections)
        // 复算地区：search 内部用的是同一个纯函数、同一份 sections，结果必然一致。
        let resolvedSection = SectionMatcher.resolve(retrievalQuery, sections: sections)
        
        let start = Date()
        let matches: [QuestionRepository.Match]
        do {
            matches = try await repository.search(
                retrievalQuery,
                resolvedSection: resolvedSection,
                topK: RAGConfiguration.topK,
                maxDistance: RAGConfiguration.maxDistance
            )
        } catch {
            telemetry.log("[RAG][Retrieve] skip: search failed \(error)")
            return nil
        }
        
        guard !matches.isEmpty else {
            telemetry.log("[RAG] skip: 本地区无命中 section=\(resolvedSection.map(String.init) ?? "nil")")
            return nil
        }

        #if DEBUG
        let elapsed = String(format: "%.2f", Date().timeIntervalSince(start))
        let brief = matches.map { "\($0.question.id)@\(String(format: "%.4f", $0.distance))" }
            .joined(separator: ", ")
        telemetry.log("[RAG][Retrieve] matches=\(matches.count), elapsed=\(elapsed)s, id@distance=\(brief)")
        #endif
        
        return QuestionRetrieval(query: retrievalQuery, matches: matches)
    }

    // MARK: - 题库统计
    //
    // 「江苏省科目一有多少条」问的是题库自身，不是驾考知识。
    // 地区只存在于 section 列，题干里一次都没出现过省名，向量检索必然只能召回噪音。
    // 所以这条分支绕开检索，用 SQL 聚合出数，答案由代码拼好直接吐给用户 ——
    // 模型一旦碰到数字就会编，和「引用必须可溯源」是同一个原则。

    /// 题库统计分支的唯一入口。
    ///
    /// 日志在入口就记：判断在这里做，证据也只能在这里留下。
    /// 以前这句只在「命中统计意图」之后打，于是「不是统计问题」这个最常见的结果
    /// 在日志里完全看不见，只能靠调用方那句代记去猜 —— 调用方一改日志，证据就没了。
    func questionBankAnswer(for request: StreamRequest) async -> String? {
        let raw = request.messages.last?.content ?? ""
        telemetry.log("[RAG][题库统计] begin: query=\(String(reflecting: raw))")

        // 统计分支也要看到改写后的句子：「江苏省有几道题？」之后接「上海呢？」，
        // 拿原话判不出统计意图，会被当成检索问题，最后落进「题库没这道题」。
        // 改写是纯函数、同一份历史同一份 sections，和检索里算出来的必然一致。
        let history = request.messages.dropLast().filter { $0.role == .user }.map(\.content)
        var sections: [QuestionSection] = []
        if let repository = await repository(), let loaded = try? repository.sections() {
            sections = loaded
        }
        // 没有地区表就不做槽位替换：拼出来会是「江苏省有几道题？ 上海呢」，
        // 比原话更容易被判成江苏。
        let query = sections.isEmpty
            ? raw
            : QueryComposer.compose(history: history, current: raw, sections: sections)
        if query != raw {
            telemetry.log("[RAG][题库统计] follow-up: input=\(String(reflecting: raw)), rewritten=\(String(reflecting: query))")
        }

        guard let intent = ChatRequestPolicy.questionBankQuery(for: query) else {
            telemetry.log("[RAG][题库统计] skip: not a bank query, fall through to retrieval")
            return nil
        }
        // ↓ 后面的逻辑一行不用改，`query` 就是这句改写后的


        let answer = await statAnswer(intent: intent, query: query)
        telemetry.log("[RAG][题库统计] emit: retrieval=false, LLM=false, answer=\(String(reflecting: answer))")
        return answer
    }

    /// 分支内部：每个出口都返回文案，统一由入口记「已直出」。
    private func statAnswer(intent: QuestionBankQuery, query: String) async -> String {
        // 科目二三没有笔试题，直接说明，不要数出 0 条让用户以为题库坏了。
        if intent.subjects.isEmpty, let uncovered = intent.uncoveredSubject {
            telemetry.log("[RAG][题库统计] uncovered subject=\(uncovered)")
            return "题库只覆盖科目一和科目四。\(uncovered)属于实操考试，这里没有对应的笔试题。"
        }

        guard let repository = await repository() else {
            telemetry.log("[RAG][题库统计] repository unavailable")
            return "题库暂时不可用，稍后再试。"
        }
        let sections = (try? repository.sections()) ?? []
        let targets = SectionMatcher.memberSections(query, sections: sections)
        telemetry.log("[RAG][题库统计] sectionsAvailable=\(sections.count), targetSections=\(targets)")

        do {
            if targets.isEmpty {
                return try wholeBankAnswer(intent, repository: repository)
            }
            return try regionAnswer(
                query: query, intent: intent, targets: targets,
                sections: sections, repository: repository)
        } catch {
            telemetry.log("[RAG][题库统计] 统计失败 \(error)")
            return "统计题库时出错了，稍后再试。"
        }
    }

    /// 没提到地区：按全库统计。
    private func wholeBankAnswer(
        _ intent: QuestionBankQuery,
        repository: QuestionRepository
    ) throws -> String {
        if intent.subjects.count == 1, let subject = intent.subjects.first {
            let count = try repository.questionCount(subject: subject)
            return "题库共 \(count) 条（" + subjectName(subject) + "）。"
        }

        var parts: [String] = []
        var total = 0
        for subject in [Question.Subject.one, Question.Subject.four] {
            let count = try repository.questionCount(subject: subject)
            total += count
            parts.append(subjectName(subject) + " \(count) 条")
        }
        return "题库共 \(total) 条（\(parts.joined(separator: "、"))）。"
    }

    /// 提到地区：本卷 + 下辖卷一起算，并把分卷明细说出来。
    /// 只报本卷会误导 —— 江苏省卷只有 40 条，用户会以为题库就这么点。
    private func regionAnswer(
        query: String,
        intent: QuestionBankQuery,
        targets: [Int],
        sections: [QuestionSection],
        repository: QuestionRepository
    ) throws -> String {
        let region = SectionMatcher.regionName(query, sections: sections) ?? "该地区"

        if intent.subjects.count <= 1 {
            let subject = intent.subjects.first
            var counts: [Int] = []
            for section in targets {
                counts.append(try repository.questionCount(subject: subject, section: section))
            }
            var total = 0
            for count in counts { total += count }

            var label = ""
            if let subject { label = "（" + subjectName(subject) + "）" }

            // 该地区在这个科目下一条题都没有（如浙江省卷只有科目一），
            // 直接说没有，别回一个「共 0 条」让人以为题库坏了。
            guard total > 0 else {
                return "题库里" + region + label + "暂时没有题目。"
            }

            guard targets.count > 1 else {
                return region + label + "共 \(total) 条。"
            }

            // 只列有题的卷：江苏省卷没有科目四，列一条「本卷 0 条」只会干扰阅读。
            var parts: [String] = []
            for (index, section) in targets.enumerated() where counts[index] > 0 {
                var name = "其他卷"
                if index == 0 {
                    name = "本卷"
                } else if let raw = sections.first(where: { $0.section == section })?.sectionName {
                    name = raw
                }
                parts.append(name + " \(counts[index]) 条")
            }
            guard parts.count > 1 else {
                return region + label + "共 \(total) 条。"
            }
            return region + label + "共 \(total) 条（" + parts.joined(separator: "、") + "）。"
        }

        // 同时点了多个科目：给分科目明细，避免一个大数看不出结构。
        var parts: [String] = []
        for subject in intent.subjects {
            var count = 0
            for section in targets {
                count += try repository.questionCount(subject: subject, section: section)
            }
            parts.append(subjectName(subject) + " \(count) 条")
        }
        var total = 0
        for section in targets {
            total += try repository.questionCount(subject: nil, section: section)
        }
        return region + "共 \(total) 条（\(parts.joined(separator: "、"))）。"
    }

    private func subjectName(_ subject: Question.Subject) -> String {
        switch subject {
        case .one: return "科目一"
        case .four: return "科目四"
        }
    }

    // MARK: - 基础设施

    private func repository() async -> QuestionRepository? {
        if let questions { return questions }
        do {
            let repository = try await repositoryFactory()
            questions = repository
            telemetry.log("[RAG] question repository ready")
            return repository
        } catch {
            telemetry.log("[RAG] question repository unavailable: \(error)")
            return nil
        }
    }
}
