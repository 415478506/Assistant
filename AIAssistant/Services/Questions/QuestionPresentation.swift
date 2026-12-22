import Foundation

nonisolated enum QuestionImageSource: Equatable, Sendable {
    case embedded(Data)
    case remote(URL)

    static func parse(_ raw: String?) -> Self? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let url = URL(string: value), let scheme = url.scheme,
           ["https", "http"].contains(scheme.lowercased()), url.host != nil {
            return .remote(url)
        }
        let payload: String
        if value.hasPrefix("data:image/") {
            guard let comma = value.firstIndex(of: ","), value[..<comma].contains(";base64") else { return nil }
            payload = String(value[value.index(after: comma)...])
        } else {
            payload = value
        }
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters), !data.isEmpty else {
            return nil
        }
        return .embedded(data)
    }
}

nonisolated extension Question {
    var cardKindTitle: String {
        switch kind {
        case .judgment: "判断题"
        case .singleChoice: "单选题"
        case .multipleChoice: "多选题"
        case nil: "题目"
        }
    }

    var hasCheckableAnswer: Bool {
        let correct = Set(correctLetters)
        return !correct.isEmpty && correct.isSubset(of: Set(options.map(\.letter)))
    }

    var cardImageSource: QuestionImageSource? {
        QuestionImageSource.parse(picture) ?? QuestionImageSource.parse(poster)
    }
}

nonisolated struct QuestionAnswerState {
    private(set) var selected: Set<String> = []
    private(set) var isSubmitted = false

    mutating func select(_ letter: String, for question: Question) {
        guard !isSubmitted, question.options.contains(where: { $0.letter == letter }) else { return }
        if question.kind == .multipleChoice {
            if !selected.insert(letter).inserted { selected.remove(letter) }
        } else {
            selected = [letter]
        }
    }

    mutating func submit(for question: Question) {
        guard !selected.isEmpty, question.hasCheckableAnswer else { return }
        isSubmitted = true
    }

    func isCorrect(for question: Question) -> Bool {
        isSubmitted && selected == Set(question.correctLetters)
    }

    mutating func reset() {
        selected = []
        isSubmitted = false
    }
}
