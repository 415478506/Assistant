// swift-tools-version: 6.2
import PackageDescription

// 数据访问与流式正文处理可独立测试，无需启动 App 或加载本地模型。
let package = Package(
    name: "DrivingQuestionDatabase",
    platforms: [.macOS(.v14), .iOS(.v17)],
    dependencies: [
        .package(path: "Dependencies/GRDB.swift-master"),
    ],
    targets: [
        .target(
            name: "QuestionStorage",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift-master")],
            path: "AIAssistant/Services/Questions",
            exclude: ["ObjectBox", "RAG", "LocalDB/prepare_db.db", "QuestionRepository.swift", "QuestionIndexCoordinator.swift"],
            sources: ["LocalDB/Question.swift", "LocalDB/QuestionDatabase.swift",
                      "QuestionEmbeddingText.swift", "RecallFilter.swift"]
        ),
        .target(
            name: "QuestionEmbedding",
            path: "AIAssistant/Services/Embedding",
            sources: ["ChineseEmbeddingService.swift", "TextChunker.swift"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "QwenResponseProcessing",
            path: "AIAssistant/Services/QwenService",
            exclude: ["QwenService.swift", "QwenToolProfile.swift", "PickQuestionsTool.swift",
                      "QwenPrewarmCoordinator.swift", "CurrentTimeTool.swift", "DeviceTimeService.swift"],
            sources: ["AIModelError.swift", "QwenResponseText.swift", "QwenLanguageModel.swift", "ToolRequirement.swift"]
        ),
        .testTarget(
            name: "QwenResponseTextTests",
            dependencies: ["QwenResponseProcessing"],
            path: "Tests/QwenResponseTextTests"
        ),
        .testTarget(
            name: "QuestionDatabaseTests",
            dependencies: ["QuestionStorage", .product(name: "GRDB", package: "GRDB.swift-master")],
            path: "Tests/QuestionDatabaseTests",
            exclude: ["README.md"]
        ),
        .testTarget(
            name: "VectorRecallTests",
            dependencies: ["QuestionStorage", "QuestionEmbedding"],
            path: "Tests/VectorRecallTests"
        ),
    ]
)
