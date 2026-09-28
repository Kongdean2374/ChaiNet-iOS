import Foundation

enum EstimateEngine {
    static func estimate(mode: TestMode, policy: TestPolicy, historicalDownloadMbps: Double? = nil, historicalUploadMbps: Double? = nil) -> Estimate {
        let latency = mode == .quick ? 3.0 : 8.0
        let discovery = mode == .quick ? 3.0 : 5.0
        let extras = mode == .advanced || mode == .multiServer ? 25.0 : mode == .full ? 12.0 : 4.0
        let minimum = discovery + latency + policy.minimumDuration * 2 + extras
        let expected = discovery + latency + policy.targetDuration * 2 + extras
        let maximum = discovery + latency + policy.maximumDuration * 2 + extras
        // With no history, the range is intentionally broad; Phase 2 can use a short preflight.
        let down = max(1, historicalDownloadMbps ?? 100)
        let up = max(1, historicalUploadMbps ?? 30)
        func bytes(_ duration: Double, _ multiplier: Double) -> Int64 {
            Int64(min(Double(Int64.max), (down + up) * 125_000 * duration * multiplier))
        }
        return Estimate(minimumSeconds: minimum, expectedSeconds: expected, maximumSeconds: maximum,
                        minimumBytes: bytes(policy.minimumDuration, 0.4), expectedBytes: bytes(policy.targetDuration, 1),
                        maximumBytes: bytes(policy.maximumDuration, historicalDownloadMbps == nil ? 8 : 1.8),
                        throughputSource: historicalDownloadMbps == nil ? "沒有歷史資料；使用寬範圍假設（尚無 preflight）" : "歷史網路量測")
    }
}
