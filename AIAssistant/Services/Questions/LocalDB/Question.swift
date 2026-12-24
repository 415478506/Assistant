import Foundation
import GRDB

/// `question_simple` 表的一行题目记录。
/// 数据库列名与 Swift 属性名不一致，统一通过 `CodingKeys` 映射。
nonisolated struct Question: Identifiable, Hashable, Sendable, Decodable, FetchableRecord {
    /// 题型，对应 `Type` 列。
    nonisolated enum Kind: Int, Sendable {
        case judgment = 1       // 判断题：opt_a 正确 / opt_b 错误
        case singleChoice = 2   // 单选题：四个选项
        case multipleChoice = 3 // 多选题：四个选项
    }

    /// 科目，对应 `kemu` 列。
    nonisolated enum Subject: Int, Sendable {
        case one = 1
        case four = 4
    }

    /// 单个选项。
    nonisolated struct Option: Identifiable, Hashable, Sendable {
        let letter: String
        let text: String

        var id: String { letter }
    }

    let id: Int64                 // _id
    let type: Int?                // Type
    let section: Int?             // section
    let subjectID: Int?           // kemu
    let pointID: String?          // point_id
    let errorRate: Double?        // error_rate
    let mediaURL: String?         // media_url
    let poster: String?           // poster
    let optionA: String?          // opt_a
    let optionB: String?          // opt_b
    let optionC: String?          // opt_c
    let optionD: String?          // opt_d
    let explanation: String?      // explain
    let ask: String?              // ask
    let answer: String?           // answer，四位 0/1 掩码，依次表示 A~D
    let picture: String?          // pic
    let isNew: Int?               // is_new
    let degree: Int?              // degree
    let knowledge: String?        // knowledge，英文逗号分隔的知识点
    let sectionName: String?      // section_name

    enum CodingKeys: String, CodingKey {
        case id = "_id"
        case type = "Type"
        case section
        case subjectID = "kemu"
        case pointID = "point_id"
        case errorRate = "error_rate"
        case mediaURL = "media_url"
        case poster
        case optionA = "opt_a"
        case optionB = "opt_b"
        case optionC = "opt_c"
        case optionD = "opt_d"
        case explanation = "explain"
        case ask
        case answer
        case picture = "pic"
        case isNew = "is_new"
        case degree
        case knowledge
        case sectionName = "section_name"
    }
}

nonisolated extension Question {
    var kind: Kind? { type.flatMap(Kind.init(rawValue:)) }

    var subject: Subject? { subjectID.flatMap(Subject.init(rawValue:)) }

    /// 去掉空白后仍非空的选项，按 A、B、C、D 排序。
    var options: [Option] {
        let candidates: [(String, String?)] = [
            ("A", optionA), ("B", optionB), ("C", optionC), ("D", optionD),
        ]
        return candidates.compactMap { letter, text in
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return Option(letter: letter, text: text)
        }
    }

    /// 正确选项字母，例如 `"0100"` 解析为 `["B"]`。
    var correctLetters: [String] {
        guard let answer else { return [] }
        let letters = ["A", "B", "C", "D"]
        return answer.prefix(letters.count).enumerated().compactMap { index, flag in
            flag == "1" ? letters[index] : nil
        }
    }

    /// 正确选项的文本，例如判断题答错时返回 `"错误"`。
    var correctAnswerText: String {
        let letters = Set(correctLetters)
        return options.filter { letters.contains($0.letter) }.map(\.text).joined(separator: "、")
    }

    var knowledgeTags: [String] {
        guard let knowledge else { return [] }
        return knowledge.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var isNewQuestion: Bool { isNew == 1 }
}

/// 按 `section` 聚类的章节信息。
nonisolated struct QuestionSection: Identifiable, Hashable, Sendable, Decodable, FetchableRecord {
    let section: Int
    let sectionName: String?
    let questionCount: Int

    var id: Int { section }

    enum CodingKeys: String, CodingKey {
        case section
        case sectionName = "section_name"
        case questionCount = "questionCount"
    }
}
