import XCTest
@testable import ChaiNet

final class CoreTests: XCTestCase {
    func testPercentileAndJitter() {
        XCTAssertEqual(StatisticsEngine.median([9, 1, 5]), 5)
        XCTAssertEqual(StatisticsEngine.percentile([0, 10], 0.9), 9, accuracy: 0.0001)
        XCTAssertEqual(StatisticsEngine.jitter([LatencySample(elapsed: 0, milliseconds: 10), LatencySample(elapsed: 1, milliseconds: 20), LatencySample(elapsed: 2, milliseconds: 15)]), 7.5)
    }

    func testRollingStatistics() {
        XCTAssertEqual(StatisticsEngine.rollingMean([1, 2, 3, 4], count: 2), 3.5)
        XCTAssertEqual(StatisticsEngine.rollingVariance([1, 2, 3, 4], count: 2), 0.25)
        XCTAssertEqual(StatisticsEngine.coefficientOfVariation([10, 10]), 0)
        let samples = (0..<5).map { ThroughputSample(elapsed: Double($0) * 0.2, mbps: 100,
                                                    bytes: 2_500_000, activeStreams: 2) }
        let summary = StatisticsEngine.throughput(samples)
        XCTAssertEqual(summary?.oneSecondSustainedMbps ?? 0, 100, accuracy: 0.001)
        XCTAssertNil(summary?.threeSecondSustainedMbps)
    }

    func testReliabilityAndTimeLimits() {
        var policy = TestPolicy.forMode(.quick)
        policy.minSamples = 10
        let steady = (0..<20).map { ThroughputSample(elapsed: Double($0) * 0.2, mbps: 100, bytes: 2_500_000, activeStreams: 4) }
        let stable = ReliabilityEngine.assess(steady, policy: policy)
        XCTAssertEqual(stable.state, .excellent)
        XCTAssertEqual(AdaptiveDurationEngine.decide(elapsed: 8, currentTarget: 12, policy: policy, assessment: stable, rampUpComplete: true), .finish)
        XCTAssertEqual(AdaptiveDurationEngine.decide(elapsed: 18, currentTarget: 18, policy: policy, assessment: stable, rampUpComplete: false), .maximumReached)
        let insufficient = ReliabilityEngine.assess([], policy: policy)
        XCTAssertEqual(AdaptiveDurationEngine.decide(elapsed: 12, currentTarget: 12, policy: policy, assessment: insufficient, rampUpComplete: false), .continueUntil(14))
        XCTAssertEqual(ReliabilityEngine.assess(steady, policy: policy, pathChanged: true).state, .acceptable)
    }

    func testEstimateAndScale() {
        let p = TestPolicy.forMode(.quick)
        let unknown = EstimateEngine.estimate(mode: .quick, policy: p)
        let known = EstimateEngine.estimate(mode: .quick, policy: p, historicalDownloadMbps: 1000, historicalUploadMbps: 100)
        let preflight = EstimateEngine.estimate(mode: .quick, policy: p, preflightDownloadMbps: 500)
        XCTAssertLessThan(unknown.minimumBytes, unknown.maximumBytes)
        XCTAssertGreaterThan(known.expectedBytes, unknown.expectedBytes)
        XCTAssertGreaterThan(preflight.expectedBytes, unknown.expectedBytes)
        var scale = ChartScaleEngine()
        let expanded = scale.update(values: [10, 100], elapsed: 1, startAtZero: true)
        let shrunk = scale.update(values: [10], elapsed: 2, startAtZero: true)
        XCTAssertLessThan(shrunk.upperBound, expanded.upperBound)
        XCTAssertGreaterThan(shrunk.upperBound, 10)
    }

    func testProfileRequiresMoreThanPublicIP() {
        let a = NetworkFingerprint(interface: "Wi-Fi", ssid: "home", publicIPv4Prefix: "1.2.3", publicIPv6Prefix: nil, asn: nil, isp: nil, expensive: false, constrained: false)
        let b = NetworkFingerprint(interface: "Wi-Fi", ssid: "home", publicIPv4Prefix: "1.2.4", publicIPv6Prefix: nil, asn: nil, isp: nil, expensive: false, constrained: false)
        let c = NetworkFingerprint(interface: "Cellular", ssid: nil, publicIPv4Prefix: "1.2.3", publicIPv6Prefix: nil, asn: nil, isp: nil, expensive: true, constrained: false)
        XCTAssertGreaterThan(NetworkProfileEngine.match(a, b).confidence, NetworkProfileEngine.match(a, c).confidence)
    }

    func testHistoricalBaselineNeedsThreeMatchingSessions() {
        let policy = TestPolicy.forMode(.quick)
        let estimate = EstimateEngine.estimate(mode: .quick, policy: policy)
        let context = NetworkSnapshot(capturedAt: Date(), interface: "Wi-Fi", expensive: false,
                                      constrained: false, publicIPv4: "1.2.3.4", publicIPv6: "2001:db8:1:2::1", ssid: "home")
        let server = ServerDescriptor(id: "server", name: "Test", city: "", provider: "", downloadEndpoint: nil, uploadEndpoint: nil, pingEndpoint: nil)
        func session(_ speed: Double) -> SessionResult {
            SessionResult(startedAt: Date(), mode: .quick, status: .completed, isSimulated: false,
                          configuration: policy, estimate: estimate, actualDuration: 30, actualBytes: 1_000_000,
                          context: context, selectedServer: server,
                          latencySamples: [LatencySample(elapsed: 1, milliseconds: 10)],
                          downloadSamples: [ThroughputSample(elapsed: 2, mbps: speed, bytes: 1, activeStreams: 1)],
                          uploadSamples: [ThroughputSample(elapsed: 3, mbps: 50, bytes: 1, activeStreams: 1)],
                          networkEvents: [], downloadReliability: nil, uploadReliability: nil)
        }
        let current = session(50)
        XCTAssertNil(HistoricalBaselineEngine.compare(current: current, history: [session(100), session(100)]))
        let comparison = HistoricalBaselineEngine.compare(current: current, history: [session(100), session(100), session(100)])
        XCTAssertEqual(comparison?.downloadDeviationPercent ?? 0, -50, accuracy: 0.001)
    }

    func testPreviousSessionSchemaCanBeRead() throws {
        let policy = TestPolicy.forMode(.quick)
        let session = SessionResult(startedAt: Date(), mode: .quick, status: .completed, isSimulated: true,
                                    configuration: policy, estimate: EstimateEngine.estimate(mode: .quick, policy: policy),
                                    actualDuration: 1, actualBytes: 0,
                                    context: NetworkSnapshot(capturedAt: Date(), interface: nil, expensive: nil,
                                                             constrained: nil, publicIPv4: nil, publicIPv6: nil, ssid: nil),
                                    selectedServer: nil, latencySamples: [], downloadSamples: [], uploadSamples: [],
                                    networkEvents: [], downloadReliability: nil, uploadReliability: nil)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        json.removeValue(forKey: "downloadLoadedLatencySamples")
        json.removeValue(forKey: "uploadLoadedLatencySamples")
        json.removeValue(forKey: "httpMetrics")
        let decoded = try JSONDecoder().decode(SessionResult.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.downloadLoadedLatencySamples.isEmpty)
        XCTAssertTrue(decoded.httpMetrics.isEmpty)
        XCTAssertEqual(AnalysisEngine.analyze(decoded).uploadCongestion.result, "樣本不足")
    }

    func testServerManifestRequiresHTTPS() {
        let valid = ServerDiscoveryEngine.builtIn
        XCTAssertTrue(ServerDiscoveryEngine.isUsable(valid))
        var invalid = valid
        invalid.uploadEndpoint = URL(string: "http://example.com/__up")
        XCTAssertFalse(ServerDiscoveryEngine.isUsable(invalid))
        invalid.uploadEndpoint = nil
        XCTAssertFalse(ServerDiscoveryEngine.isUsable(invalid))
    }
}
