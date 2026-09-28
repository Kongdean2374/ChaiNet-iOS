import Foundation

enum EstimateEngine {
    static func estimate(mode: TestMode, policy: TestPolicy, historicalDownloadMbps: Double? = nil,
                         historicalUploadMbps: Double? = nil, preflightDownloadMbps: Double? = nil) -> Estimate {
        let latency = mode == .quick ? 3.0 : 8.0
        let discovery = mode == .quick ? 3.0 : 5.0
        let extras = mode == .advanced || mode == .multiServer ? 25.0 : mode == .full ? 12.0 : 4.0
        let directions = mode == .multiServer ? 4.0 : 2.0
        let minimum = discovery + latency + policy.minimumDuration * directions + extras
        let expected = discovery + latency + policy.targetDuration * directions + extras
        let maximum = discovery + latency + policy.maximumDuration * directions + extras
        // With no history, the range is intentionally broad; Phase 2 can use a short preflight.
        let down = max(1, historicalDownloadMbps ?? preflightDownloadMbps ?? 100)
        let up = max(1, historicalUploadMbps ?? preflightDownloadMbps.map { $0 * 0.2 } ?? 30)
        func bytes(_ duration: Double, _ multiplier: Double) -> Int64 {
            Int64(min(Double(Int64.max), (down + up) * 125_000 * duration * multiplier))
        }
        return Estimate(minimumSeconds: minimum, expectedSeconds: expected, maximumSeconds: maximum,
                        minimumBytes: bytes(policy.minimumDuration * directions / 2, 0.4),
                        expectedBytes: bytes(policy.targetDuration * directions / 2, 1),
                        maximumBytes: bytes(policy.maximumDuration * directions / 2, historicalDownloadMbps == nil ? 20 : 1.8),
                        throughputSource: historicalDownloadMbps != nil ? "歷史網路量測" :
                            preflightDownloadMbps != nil ? "約一秒預探測；不是正式測速" : "沒有歷史資料；使用寬範圍假設")
    }
}

struct BandwidthPreflightEngine {
    func probe() async -> Double? {
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=2097152&t=\(UUID().uuidString)") else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let start = Date()
        guard let result = try? await session.data(from: url),
              (result.1 as? HTTPURLResponse)?.statusCode == 200, result.0.count >= 65_536 else { return nil }
        let duration = max(0.01, Date().timeIntervalSince(start))
        return Double(result.0.count) * 8 / duration / 1_000_000
    }
}
