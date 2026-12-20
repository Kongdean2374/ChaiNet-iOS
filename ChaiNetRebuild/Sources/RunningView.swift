import SwiftUI
import Charts
import UIKit

struct RunningView: View {
    @ObservedObject var engine: MeasurementEngine
    @AppStorage("chartColor") private var chartColorName = "blue"

    private var chartColor: Color { ChartPalette.color(for: chartColorName) }

    private var activeRate: Double {
        switch engine.currentPhase {
        case .download: return engine.currentDownloadMbps
        case .upload: return engine.currentUploadMbps
        default: return 0
        }
    }

    private var stageText: String {
        guard let phase = engine.currentPhase else { return "準備中…" }
        let index: String
        switch phase {
        case .idle: index = "階段 1/3"
        case .download: index = "階段 2/3"
        case .upload: index = "階段 3/3"
        }
        return "\(index) · \(phase.displayName)"
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text(stageText)
                    .font(.headline)
                ProgressView(value: engine.phaseProgress)
                Text(String(format: "剩餘約 %.0f 秒", engine.phaseRemainingSeconds))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if engine.currentPhase == .idle || engine.currentPhase == nil {
                VStack(spacing: 4) {
                    Text(engine.currentLatencyMs.map { String(format: "%.0f", $0) } ?? "—")
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                    Text("目前延遲 ms")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 4) {
                    Text(String(format: "%.0f", activeRate))
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                    Text("Mbps")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Chart(engine.liveSamples) { sample in
                LineMark(
                    x: .value("秒", sample.elapsed),
                    y: .value("Mbps", sample.activeRate)
                )
                .foregroundStyle(chartColor)
            }
            .chartXAxisLabel("秒")
            .chartYAxisLabel("Mbps")
            .frame(height: 180)

            HStack(spacing: 24) {
                VStack(spacing: 2) {
                    Text(engine.currentLatencyMs.map { String(format: "%.0f ms", $0) } ?? "—")
                        .font(.headline)
                    Text(engine.currentPhase == .idle ? "延遲" : "負載延遲")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    Text(String(format: "%.2f GB", Double(engine.totalBytes) / 1_000_000_000.0))
                        .font(.headline)
                    Text("已用流量")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    Text(String(format: "↓ %.0f / ↑ %.0f", engine.currentDownloadMbps, engine.currentUploadMbps))
                        .font(.headline)
                    Text("下載 / 上傳 Mbps")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Button(role: .destructive) {
                engine.cancel()
            } label: {
                Text("取消測試")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}
