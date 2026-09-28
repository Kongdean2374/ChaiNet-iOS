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
        XCTAssertLessThan(unknown.minimumBytes, unknown.maximumBytes)
        XCTAssertGreaterThan(known.expectedBytes, unknown.expectedBytes)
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
}
