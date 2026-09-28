import Foundation

struct HistoricalComparison: Sendable {
    var matchingSessions: Int
    var profileConfidence: Double
    var typicalDownloadMbps: Double
    var typicalUploadMbps: Double
    var typicalHTTPRTTMilliseconds: Double
    var downloadDeviationPercent: Double
    var uploadDeviationPercent: Double
    var latencyDeviationPercent: Double
}

enum HistoricalBaselineEngine {
    static func compare(current: SessionResult, history: [SessionResult]) -> HistoricalComparison? {
        guard current.status == .completed, !current.isSimulated else { return nil }
        let fingerprint = NetworkProfileEngine.fingerprint(current.context)
        let matches = history.compactMap { previous -> (SessionResult, Double)? in
            guard previous.id != current.id, previous.status == .completed, !previous.isSimulated,
                  previous.selectedServer?.id == current.selectedServer?.id else { return nil }
            let score = NetworkProfileEngine.match(fingerprint, NetworkProfileEngine.fingerprint(previous.context)).confidence
            return score >= 0.65 ? (previous, score) : nil
        }
        guard matches.count >= 3 else { return nil }
        let down = StatisticsEngine.median(matches.map { StatisticsEngine.mean($0.0.downloadSamples.map(\.mbps)) })
        let up = StatisticsEngine.median(matches.map { StatisticsEngine.mean($0.0.uploadSamples.map(\.mbps)) })
        let rtt = StatisticsEngine.median(matches.map { StatisticsEngine.median($0.0.latencySamples.compactMap(\.milliseconds)) })
        func deviation(_ value: Double, _ baseline: Double) -> Double { baseline > 0 ? (value / baseline - 1) * 100 : 0 }
        return HistoricalComparison(matchingSessions: matches.count,
                                    profileConfidence: StatisticsEngine.mean(matches.map { $0.1 }),
                                    typicalDownloadMbps: down, typicalUploadMbps: up, typicalHTTPRTTMilliseconds: rtt,
                                    downloadDeviationPercent: deviation(StatisticsEngine.mean(current.downloadSamples.map(\.mbps)), down),
                                    uploadDeviationPercent: deviation(StatisticsEngine.mean(current.uploadSamples.map(\.mbps)), up),
                                    latencyDeviationPercent: deviation(StatisticsEngine.median(current.latencySamples.compactMap(\.milliseconds)), rtt))
    }
}
