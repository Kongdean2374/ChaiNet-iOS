import SwiftUI
import Charts
import UIKit

struct RunningView: View {
    @ObservedObject var engine: MeasurementEngine
    @AppStorage("chartColor") private var chartColorName = "blue"

    private var chartColor: Color { ChartPalette.color(for: chartColorName) }

    private var isIdlePhase: Bool { engine.currentPhase == .idle || engine.currentPhase == nil }

    private var activeRate: Double {
        switch engine.currentPhase {
        case .download, .singleDownload: return engine.currentDownloadMbps
        case .upload, .singleUpload: return engine.currentUploadMbps
        default: return 0
        }
    }

    private var stageText: String {
        guard let phase = engine.currentPhase else { return "準備中…" }
        return "階段 \(phase.order + 1)/5 · \(phase.displayName)"
    }

    var body: some View {
        VStack(spacing: 24) {
            stageIndicator
            bigNumber
            chart
            statsRow
            cancelButton
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    // MARK: - 階段指示

    private var stageIndicator: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(TestPhase.allCases, id: \.self) { phase in
                    let state = phaseState(phase)
                    Text(shortName(phase))
                        .font(.caption2.weight(state == .current ? .bold : .regular))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(state == .current
                                           ? AnyShapeStyle(chartColor)
                                           : AnyShapeStyle(Color.secondary.opacity(state == .done ? 0.35 : 0.15)))
                        )
                        .foregroundStyle(state == .current ? Color.white : Color.primary)
                }
            }
            Text(stageText)
                .font(.headline)
            ProgressView(value: engine.phaseProgress)
            Text(String(format: "剩餘約 %.0f 秒", engine.phaseRemainingSeconds))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private enum PhaseState { case done, current, upcoming }

    private func phaseState(_ phase: TestPhase) -> PhaseState {
        guard let current = engine.currentPhase else { return .upcoming }
        if phase.order < current.order { return .done }
        if phase.order == current.order { return .current }
        return .upcoming
    }

    private func shortName(_ phase: TestPhase) -> String {
        switch phase {
        case .idle: return "延遲"
        case .singleDownload: return "單流↓"
        case .singleUpload: return "單流↑"
        case .download: return "下載"
        case .upload: return "上傳"
        }
    }

    // MARK: - 大數字

    private var bigNumber: some View {
        VStack(spacing: 2) {
            if isIdlePhase {
                Text(engine.currentLatencyMs.map { String(format: "%.0f", $0) } ?? "—")
                    .font(.system(size: 72, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("目前延遲 ms")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(String(format: "%.0f", activeRate))
                    .font(.system(size: 72, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("Mbps")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .animation(.linear(duration: 0.1), value: activeRate)
    }

    // MARK: - 即時圖表（降採樣點、固定軸域、無動畫）

    private var chart: some View {
        Chart(engine.liveChartPoints) { point in
            LineMark(
                x: .value("秒", point.elapsed),
                y: .value(isIdlePhase ? "ms" : "Mbps", point.rate)
            )
            .foregroundStyle(chartColor)
            .interpolationMethod(.monotone)
            AreaMark(
                x: .value("秒", point.elapsed),
                y: .value(isIdlePhase ? "ms" : "Mbps", point.rate)
            )
            .foregroundStyle(chartColor.opacity(0.12))
            .interpolationMethod(.monotone)
        }
        .chartXScale(domain: 0...max(engine.phaseDurationSeconds, 1))
        .chartXAxisLabel("秒")
        .chartYAxisLabel(isIdlePhase ? "ms" : "Mbps")
        .frame(height: 180)
        // 10Hz 更新下關閉圖表動畫，避免每幀重算補間
        .transaction { $0.animation = nil }
    }

    // MARK: - 次要數據

    private var statsRow: some View {
        HStack(spacing: 12) {
            statBlock(
                value: engine.currentLatencyMs.map { String(format: "%.0f ms", $0) } ?? "—",
                label: isIdlePhase ? "延遲" : "負載延遲"
            )
            statBlock(
                value: String(format: "%.2f GB", Double(engine.totalBytes) / 1_000_000_000.0),
                label: "已用流量"
            )
            statBlock(
                value: String(format: "↓%.0f ↑%.0f", engine.currentDownloadMbps, engine.currentUploadMbps),
                label: "下載/上傳"
            )
        }
    }

    private func statBlock(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var cancelButton: some View {
        Button(role: .destructive) {
            engine.cancel()
        } label: {
            Text("取消測試")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
    }
}
