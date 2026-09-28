import Foundation

struct QualityFinding: Codable, Sendable {
    var result: String
    var reason: String
    var metricsUsed: [String: Double]
    var confidence: Double
}

struct SessionAnalysis: Codable, Sendable {
    var overall: QualityFinding
    var gaming: QualityFinding
    var streaming: QualityFinding
    var largeDownload: QualityFinding
}

enum AnalysisEngine {
    static func analyze(_ result: SessionResult) -> SessionAnalysis {
        let validRTT = result.latencySamples.compactMap(\.milliseconds)
        let loss = result.latencySamples.isEmpty ? 1 : Double(result.latencySamples.count - validRTT.count) / Double(result.latencySamples.count)
        let medianRTT = StatisticsEngine.median(validRTT)
        let jitter = StatisticsEngine.jitter(result.latencySamples)
        let down = StatisticsEngine.mean(result.downloadSamples.map(\.mbps))
        let up = StatisticsEngine.mean(result.uploadSamples.map(\.mbps))
        let loadedUp = StatisticsEngine.median(result.uploadLoadedLatencySamples.compactMap(\.milliseconds))
        let uploadDelta = result.uploadLoadedLatencySamples.isEmpty ? nil : max(0, loadedUp - medianRTT)
        let confidence = min(result.downloadReliability?.score ?? 0, result.uploadReliability?.score ?? 0) / 100
        let gamingGood = medianRTT < 60 && jitter < 20 && loss < 0.02
        let streamGood = down >= 25 && loss < 0.05
        let downloadGood = down >= 100
        var gamingMetrics = ["httpMedianRTTMs": medianRTT, "httpJitterMs": jitter, "httpFailureRate": loss]
        if let uploadDelta { gamingMetrics["uploadLoadedRTTIncreaseMs"] = uploadDelta }
        let loadedWarning = uploadDelta.map { $0 > 60 } ?? false
        let gaming = QualityFinding(result: gamingGood && !loadedWarning ? "良好" : "需注意", reason: "根據 HTTP 往返時間、相鄰延遲差、上傳負載延遲與 HTTP 請求失敗比例判斷；不代表遊戲 UDP 路徑或 IP 封包遺失。",
                                    metricsUsed: gamingMetrics, confidence: confidence)
        let streaming = QualityFinding(result: streamGood ? "良好" : "需注意", reason: "依測得下載吞吐量及 HTTP 請求成功情形判斷；實際串流仍受服務供應商影響。",
                                       metricsUsed: ["downloadMbps": down, "httpFailureRate": loss], confidence: confidence)
        let largeDownload = QualityFinding(result: downloadGood ? "快速" : "一般", reason: "依測得平均下載吞吐量判斷。",
                                           metricsUsed: ["downloadMbps": down], confidence: confidence)
        let overall = QualityFinding(result: gamingGood && streamGood ? "良好" : "需注意", reason: "合併 HTTP 延遲、下載、上傳與測量可信度。",
                                     metricsUsed: ["httpMedianRTTMs": medianRTT, "downloadMbps": down, "uploadMbps": up, "reliability": confidence], confidence: confidence)
        return SessionAnalysis(overall: overall, gaming: gaming, streaming: streaming, largeDownload: largeDownload)
    }
}
