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
    var voiceChat: QualityFinding
    var streaming: QualityFinding
    var cloudGaming: QualityFinding
    var largeDownload: QualityFinding
    var largeUpload: QualityFinding
    var uploadCongestion: QualityFinding
}

enum AnalysisEngine {
    static func analyze(_ result: SessionResult) -> SessionAnalysis {
        let validRTT = result.latencySamples.compactMap(\.milliseconds)
        let loss = result.latencySamples.isEmpty ? 1 : Double(result.latencySamples.count - validRTT.count) / Double(result.latencySamples.count)
        let medianRTT = StatisticsEngine.median(validRTT)
        let jitter = StatisticsEngine.jitter(result.latencySamples)
        let down = StatisticsEngine.mean(result.downloadSamples.map(\.mbps))
        let up = StatisticsEngine.mean(result.uploadSamples.map(\.mbps))
        let validLoadedUp = result.uploadLoadedLatencySamples.compactMap(\.milliseconds)
        let uploadDelta = validLoadedUp.count >= 5 && validRTT.count >= 5
            ? max(0, StatisticsEngine.median(validLoadedUp) - medianRTT) : nil
        let sufficient = validRTT.count >= 5 && result.downloadSamples.count >= result.configuration.minSamples &&
            result.uploadSamples.count >= result.configuration.minSamples
        let confidence = sufficient ? min(result.downloadReliability?.score ?? 0, result.uploadReliability?.score ?? 0) / 100 : 0
        let gamingGood = medianRTT < 60 && jitter < 20 && loss < 0.02
        let streamGood = down >= 25 && loss < 0.05
        let downloadGood = down >= 100
        var gamingMetrics = ["httpMedianRTTMs": medianRTT, "httpJitterMs": jitter, "httpFailureRate": loss]
        if let uploadDelta { gamingMetrics["uploadLoadedRTTIncreaseMs"] = uploadDelta }
        let loadedWarning = uploadDelta.map { $0 > 60 } ?? false
        let gaming = QualityFinding(result: !sufficient ? "樣本不足" : gamingGood && !loadedWarning ? "良好" : "需注意", reason: "根據 HTTP 往返時間、相鄰延遲差、上傳負載延遲與 HTTP 請求失敗比例判斷；不代表遊戲 UDP 路徑或 IP 封包遺失。",
                                    metricsUsed: gamingMetrics, confidence: confidence)
        let streaming = QualityFinding(result: !sufficient ? "樣本不足" : streamGood ? "良好" : "需注意", reason: "依測得下載吞吐量及 HTTP 請求成功情形判斷；實際串流仍受服務供應商影響。",
                                       metricsUsed: ["downloadMbps": down, "httpFailureRate": loss], confidence: confidence)
        let voiceGood = medianRTT < 150 && jitter < 30 && loss < 0.03
        let voice = QualityFinding(result: !sufficient ? "樣本不足" : voiceGood ? "良好" : "需注意", reason: "依 HTTP 往返時間、抖動及請求失敗比例判斷；語音服務的 UDP 路徑未直接測量。",
                                   metricsUsed: ["httpMedianRTTMs": medianRTT, "httpJitterMs": jitter, "httpFailureRate": loss],
                                   confidence: confidence * 0.8)
        let cloudGood = medianRTT < 40 && jitter < 10 && down >= 25 && !loadedWarning
        let cloud = QualityFinding(result: !sufficient ? "樣本不足" : cloudGood ? "可能順暢" : "需注意", reason: "依目前測試節點的 HTTP 延遲及下載能力推估；雲端遊戲實際節點未測量。",
                                   metricsUsed: ["httpMedianRTTMs": medianRTT, "httpJitterMs": jitter, "downloadMbps": down],
                                   confidence: confidence * 0.65)
        let largeDownload = QualityFinding(result: !sufficient ? "樣本不足" : downloadGood ? "快速" : "一般", reason: "依測得平均下載吞吐量判斷。",
                                           metricsUsed: ["downloadMbps": down], confidence: confidence)
        let largeUpload = QualityFinding(result: !sufficient ? "樣本不足" : up >= 20 ? "快速" : "一般", reason: "依測得平均上傳吞吐量判斷。",
                                         metricsUsed: ["uploadMbps": up], confidence: confidence)
        let congestion = QualityFinding(result: uploadDelta.map { $0 > 60 ? "負載延遲明顯增加" : "未見明顯增加" } ?? "樣本不足",
                                        reason: "比較多次上傳負載 HTTP RTT 中位數與閒置 RTT；不是對路由器佇列的直接測量。",
                                        metricsUsed: uploadDelta.map { ["uploadLoadedRTTIncreaseMs": $0] } ?? [:],
                                        confidence: uploadDelta == nil ? 0 : confidence * 0.8)
        let overall = QualityFinding(result: !sufficient ? "樣本不足" : gamingGood && streamGood ? "良好" : "需注意", reason: "合併 HTTP 延遲、下載、上傳與測量可信度。",
                                     metricsUsed: ["httpMedianRTTMs": medianRTT, "downloadMbps": down, "uploadMbps": up, "reliability": confidence], confidence: confidence)
        return SessionAnalysis(overall: overall, gaming: gaming, voiceChat: voice, streaming: streaming,
                               cloudGaming: cloud, largeDownload: largeDownload, largeUpload: largeUpload,
                               uploadCongestion: congestion)
    }
}
