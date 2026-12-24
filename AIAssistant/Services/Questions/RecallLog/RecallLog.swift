//
//  RecallLog.swift
//  AIAssistant
//
//  Created by Agent on 2026/12/24.
//

import Foundation

/// 把每次语义召回追加到 Documents/recall-log.csv。
/// 列格式与标定用的 BenchmarkCases.csv 完全一致，导出后只需补 expectedIds 一列。
/// 第 5 列 top1Hint 只是给你标注时看的，测试脚本会忽略它。
enum RecallLog {

    private static let lock = NSLock()

    static var fileURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("recall-log.csv")
    }

    static func append(query: String, matches: [QuestionRepository.Match]) {
        #if DEBUG
        lock.lock()
        defer { lock.unlock() }

        let caseID = "r\(Int(Date().timeIntervalSince1970 * 1000))"
        let hits = matches
            .map { "\($0.question.id):\(String(format: "%.4f", $0.distance))" }
            .joined(separator: "|")
        let top1 = String((matches.first?.question.ask ?? "").prefix(30))

        var payload = ""
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            payload += "caseId,query,expectedIds,hits,top1Hint\n"
        }
        payload += "\(caseID),\(escape(query)),,\(hits),\(escape(top1))\n"

        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(Data(payload.utf8))
        } else {
            try? payload.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        #endif
    }

    /// 含逗号/引号/换行时包双引号，内部引号翻倍。
    private static func escape(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

