import Foundation

enum ReliabilityEngine {
    static func assess(_ samples: [ThroughputSample], policy: TestPolicy, rampUpComplete: Bool = true, pathChanged: Bool = false, connectionFailures: Int = 0) -> ReliabilityAssessment {
        let values = samples.map(\.mbps).filter { $0.isFinite && $0 >= 0 }
        guard values.count >= policy.minSamples else {
            return ReliabilityAssessment(score: min(35, Double(values.count) / Double(max(1, policy.minSamples)) * 35), state: .insufficient, reasons: ["有效樣本不足"], sampleCount: values.count, coefficientOfVariation: StatisticsEngine.coefficientOfVariation(values))
        }
        let trimmed = Array(values.dropFirst(min(values.count / 5, Int(2 / max(policy.sampleInterval, 0.01)))))
        let cv = StatisticsEngine.coefficientOfVariation(trimmed)
        let windowSize = min(trimmed.count / 2, max(2, Int(policy.stabilityWindow / max(policy.sampleInterval, 0.01))))
        let recent = StatisticsEngine.mean(Array(trimmed.suffix(windowSize)))
        let previous = StatisticsEngine.mean(Array(trimmed.dropLast(windowSize).suffix(windowSize)))
        let trend = previous > 0 ? (recent - previous) / previous : 0
        let spread = StatisticsEngine.percentile(trimmed, 0.9) - StatisticsEngine.percentile(trimmed, 0.1)
        let average = StatisticsEngine.mean(trimmed)
        var reasons: [String] = []
        var score = 100.0
        if cv > 0.12 { reasons.append("吞吐量波動偏高"); score -= min(35, (cv - 0.12) * 85) }
        if trend > 0.08 { reasons.append("速度仍在上升"); score -= min(25, trend * 100) }
        if abs(trend) > 0.15 { reasons.append("近期速度尚未收斂"); score -= 12 }
        if average > 0 && spread / average > 0.45 { reasons.append("P10 至 P90 差距偏大"); score -= 10 }
        if !rampUpComplete { reasons.append("並行連線尚未完成爬升"); score -= 25 }
        if pathChanged { reasons.append("測試期間網路路徑改變"); score -= 35 }
        if connectionFailures > 0 { reasons.append("測試連線失敗 \(connectionFailures) 次"); score -= min(30, Double(connectionFailures) * 10) }
        score = min(100, max(0, score))
        let state: ReliabilityState = score >= 90 ? .excellent : score >= 78 ? .good : score >= 60 ? .acceptable : .unstable
        return ReliabilityAssessment(score: score, state: state, reasons: reasons, sampleCount: values.count, coefficientOfVariation: cv)
    }
}

enum DurationDecision: Equatable {
    case continueUntil(Double)
    case finish
    case maximumReached
}

enum AdaptiveDurationEngine {
    static func decide(elapsed: Double, currentTarget: Double, policy: TestPolicy, assessment: ReliabilityAssessment, rampUpComplete: Bool) -> DurationDecision {
        if elapsed >= policy.maximumDuration { return .maximumReached }
        if elapsed >= policy.minimumDuration && rampUpComplete && assessment.sampleCount >= policy.minSamples && assessment.score >= policy.reliabilityTarget && assessment.reasons.isEmpty {
            return .finish
        }
        if elapsed >= currentTarget {
            return .continueUntil(min(policy.maximumDuration, currentTarget + policy.extensionStep))
        }
        return .continueUntil(currentTarget)
    }
}
