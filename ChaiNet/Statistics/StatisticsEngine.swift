import Foundation

enum StatisticsEngine {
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
