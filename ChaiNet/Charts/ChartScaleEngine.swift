import Foundation

struct ChartScaleEngine {
    private(set) var lower = 0.0
    private(set) var upper = 10.0

    mutating func update(values: [Double], elapsed: Double, startAtZero: Bool) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        guard let minValue = finite.min(), let maxValue = finite.max() else { return lower...upper }
        let span = max(1, maxValue - minValue)
        let targetLower = startAtZero ? 0 : max(0, minValue - span * 0.15)
        let targetUpper = max(targetLower + 1, maxValue + max(span * 0.15, maxValue * 0.06))
        if targetUpper > upper { upper = targetUpper }
        else if targetUpper < upper * 0.72 { upper = upper * 0.9 + targetUpper * 0.1 }
        if !startAtZero {
            if targetLower < lower { lower = targetLower }
            else { lower = lower * 0.9 + targetLower * 0.1 }
        } else { lower = 0 }
        upper = max(upper, lower + 1)
        return lower...upper
    }
}
