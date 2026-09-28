import Foundation

enum StatisticsEngine {
    static func throughput(_ samples: [ThroughputSample]) -> ThroughputStatistics? {
        guard !samples.isEmpty else { return nil }
        let values = samples.map(\.mbps)
        let duration = samples.reduce(0) { $0 + max(0, $1.intervalSeconds) }
        let bytes = samples.reduce(Int64(0)) { $0 + $1.bytes }
        func windows(_ seconds: Double) -> [Double] {
            guard seconds > 0 else { return [] }
            var result: [Double] = []
            for end in samples.indices {
                var span = 0.0
                var total: Int64 = 0
                var index = end
                while true {
                    span += max(0, samples[index].intervalSeconds)
                    total += samples[index].bytes
                    if span >= seconds || index == 0 { break }
                    index -= 1
                }
                if span >= seconds * 0.9 && span > 0 {
                    result.append(Double(total) * 8 / span / 1_000_000)
                }
            }
            return result
        }
        let one = windows(1)
        let three = windows(3)
        let five = windows(5)
        let steady = median(Array(values.suffix(max(1, values.count / 2))))
        let firstStable = steady > 0 ? samples.first { $0.mbps >= steady * 0.9 } : nil
        return ThroughputStatistics(meanMbps: mean(values), medianMbps: median(values),
                                    peakMbps: values.max() ?? 0, p10Mbps: percentile(values, 0.1),
                                    p90Mbps: percentile(values, 0.9), p95Mbps: percentile(values, 0.95),
                                    oneSecondSustainedMbps: one.max(), threeSecondSustainedMbps: three.max(),
                                    fiveSecondSustainedMbps: five.max(), lowestOneSecondMbps: one.min(),
                                    transferredBytes: bytes, durationSeconds: duration,
                                    standardDeviationMbps: standardDeviation(values),
                                    coefficientOfVariation: coefficientOfVariation(values),
                                    rampUpSeconds: firstStable.map { $0.elapsed - (samples.first?.elapsed ?? 0) })
    }
    static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(max(fraction, 0), 1) * Double(sorted.count - 1)
        let lower = Int(index)
        let upper = min(lower + 1, sorted.count - 1)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (index - Double(lower))
    }

    static func median(_ values: [Double]) -> Double { percentile(values, 0.5) }

    static func variance(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let average = mean(values)
        return values.reduce(0) { $0 + pow($1 - average, 2) } / Double(values.count)
    }

    static func standardDeviation(_ values: [Double]) -> Double { sqrt(variance(values)) }

    static func coefficientOfVariation(_ values: [Double]) -> Double {
        let average = mean(values)
        return average > 0 ? standardDeviation(values) / average : 0
    }

    static func jitter(_ samples: [LatencySample]) -> Double {
        let valid = samples.compactMap(\.milliseconds)
        guard valid.count > 1 else { return 0 }
        let differences = zip(valid, valid.dropFirst()).map { abs($0 - $1) }
        return mean(differences)
    }

    static func rollingMean(_ values: [Double], count: Int) -> Double {
        mean(Array(values.suffix(max(1, count))))
    }

    static func rollingVariance(_ values: [Double], count: Int) -> Double {
        variance(Array(values.suffix(max(1, count))))
    }
}
