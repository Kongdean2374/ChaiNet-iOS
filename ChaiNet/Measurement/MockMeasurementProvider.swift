import Foundation

/// Simulated measurements only. Never use these values as real network evidence.
struct MockMeasurementProvider: MeasurementProviding {
    func run(mode: TestMode, policy: TestPolicy, estimate: Estimate,
             onEvent: @escaping @MainActor (MeasurementEvent) -> Void) async throws -> SessionResult {
        let startedAt = Date()
        let context = NetworkSnapshot(capturedAt: startedAt, interface: nil, expensive: nil, constrained: nil, publicIPv4: nil, publicIPv6: nil, ssid: nil)
        var latency: [LatencySample] = []
        var download: [ThroughputSample] = []
        var upload: [ThroughputSample] = []
        var byteCount: Int64 = 0
        var elapsed = 0.0
        onEvent(.stage(.discovery))
        try await Task.sleep(for: .milliseconds(350))
        onEvent(.stage(.latency))
        for index in 0..<15 {
            try Task.checkCancellation()
            let value = 14.0 + sin(Double(index) * 1.7) * 2.1
            let sample = LatencySample(elapsed: elapsed, milliseconds: value)
            latency.append(sample)
            onEvent(.latency(sample))
            try await Task.sleep(for: .milliseconds(100))
            elapsed += 0.1
        }
        for (stage, base) in [(MeasurementStage.download, 720.0), (.upload, 170.0)] {
            onEvent(.stage(stage))
            var directionElapsed = 0.0
            var target = policy.targetDuration
            var directionSamples: [ThroughputSample] = []
            while true {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(200))
                directionElapsed += policy.sampleInterval
                elapsed += policy.sampleInterval
                let ramp = min(1, directionElapsed / 3)
                let mbps = max(0, base * ramp * (1 + 0.045 * sin(directionElapsed * 2.4)))
                let bytes = Int64(mbps * 125_000 * policy.sampleInterval)
                byteCount += bytes
                let sample = ThroughputSample(elapsed: elapsed, mbps: mbps, bytes: bytes,
                                              activeStreams: directionElapsed < 1 ? 1 : directionElapsed < 2 ? 2 : 4)
                directionSamples.append(sample)
                let assessment = ReliabilityEngine.assess(directionSamples, policy: policy, rampUpComplete: directionElapsed >= 3)
                onEvent(.throughput(stage, sample, assessment))
                switch AdaptiveDurationEngine.decide(elapsed: directionElapsed, currentTarget: target, policy: policy,
                                                     assessment: assessment, rampUpComplete: directionElapsed >= 3) {
                case .finish, .maximumReached: break
                case .continueUntil(let next):
                    target = next
                    continue
                }
                break
            }
            if stage == .download { download = directionSamples } else { upload = directionSamples }
        }
        onEvent(.stage(.analysis))
        try await Task.sleep(for: .milliseconds(250))
        let result = SessionResult(startedAt: startedAt, mode: mode, status: .completed,
                                   isSimulated: true, configuration: policy, estimate: estimate,
                                   actualDuration: Date().timeIntervalSince(startedAt), actualBytes: byteCount,
                                   context: context, selectedServer: nil, latencySamples: latency,
                                   downloadSamples: download, uploadSamples: upload,
                                   downloadStatistics: StatisticsEngine.throughput(download),
                                   uploadStatistics: StatisticsEngine.throughput(upload),
                                   networkEvents: [],
                                   downloadReliability: ReliabilityEngine.assess(download, policy: policy),
                                   uploadReliability: ReliabilityEngine.assess(upload, policy: policy))
        onEvent(.finished(result))
        return result
    }
}
