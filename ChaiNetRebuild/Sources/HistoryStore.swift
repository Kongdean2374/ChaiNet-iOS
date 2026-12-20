import Foundation

/// 歷史紀錄：每份報告存為 Documents/History/<id>.json，最多保留最近 100 次。
enum HistoryStore {
    static let maxRecords = 100

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("History", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func save(_ report: TestReport) {
        let url = directory.appendingPathComponent("\(report.id.uuidString).json")
        if let data = try? encoder().encode(report) {
            try? data.write(to: url, options: .atomic)
        }
        prune()
    }

    static func loadAll() -> [TestReport] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }
        let decoder = decoder()
        var reports: [TestReport] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let report = try? decoder.decode(TestReport.self, from: data) {
                reports.append(report)
            }
        }
        return reports.sorted { $0.startTime > $1.startTime }
    }

    static func delete(_ report: TestReport) {
        let url = directory.appendingPathComponent("\(report.id.uuidString).json")
        try? FileManager.default.removeItem(at: url)
    }

    static func prune() {
        let all = loadAll()
        if all.count > maxRecords {
            for report in all.dropFirst(maxRecords) {
                delete(report)
            }
        }
    }
}
