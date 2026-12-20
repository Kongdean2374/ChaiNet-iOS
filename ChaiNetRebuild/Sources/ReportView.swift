import SwiftUI
import Charts

private struct LatencyBar: Identifiable {
    var id = UUID()
    var scenario: String
    var kind: String
    var value: Double
}

struct ReportView: View {
    let report: TestReport
    /// 在測試流程（fullScreenCover）中開啟時提供，完成後可關閉整個流程；由歷史紀錄開啟時為 nil。
    var onDone: (() -> Void)? = nil

    @AppStorage("chartColor") private var chartColorName = "blue"
    @State private var exportFiles: [URL] = []

    private var chartColor: Color { ChartPalette.color(for: chartColorName) }

    private var downloadSamples: [Sample] { report.samples.filter { $0.phase == .download } }
    private var uploadSamples: [Sample] { report.samples.filter { $0.phase == .upload } }

    private var latencyBars: [LatencyBar] {
        [
            LatencyBar(scenario: "閒置", kind: "中位數", value: report.idleLatency.median),
            LatencyBar(scenario: "閒置", kind: "p95", value: report.idleLatency.p95),
            LatencyBar(scenario: "下載負載", kind: "中位數", value: report.loadedDownloadLatency.median),
            LatencyBar(scenario: "下載負載", kind: "p95", value: report.loadedDownloadLatency.p95),
            LatencyBar(scenario: "上傳負載", kind: "中位數", value: report.loadedUploadLatency.median),
            LatencyBar(scenario: "上傳負載", kind: "p95", value: report.loadedUploadLatency.p95),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                warningsSection
                summarySection
                downloadChartSection
                uploadChartSection
                latencyChartSection
                if report.timings != nil {
                    timingsSection
                }
                environmentSection
                exportSection
            }
            .padding()
        }
        .navigationTitle("測試報告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { onDone() }
                }
            }
        }
        .onAppear {
            exportFiles = Exporter.writeExportFiles(report)
        }
    }

    // MARK: - 區塊

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(report.startTime, format: .dateTime.year().month().day().hour().minute().second())
                .font(.headline)
            HStack(spacing: 12) {
                if report.completed {
                    Label("完整完成", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("未完成（中途取消）", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                }
                Text(String(format: "總流量 %.2f GB · %.0f 秒", report.totalGB, report.durationSeconds))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private var warningsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.thermalWarning {
                Label("裝置發熱（熱狀態曾達 serious 以上），本次數據可能受熱節流影響", systemImage: "thermometer.sun.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if report.completed && !report.downloadSaturated {
                Label("下載本次未達飽和（穩定段未呈現持續高原）", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if report.completed && !report.uploadSaturated {
                Label("上傳本次未達飽和（穩定段未呈現持續高原）", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let downLoss = report.packetLossDownloadPercent, let upLoss = report.packetLossUploadPercent {
                Text("丟包率（估算）下載負載 \(String(format: "%.2f", downLoss))% · 上傳負載 \(String(format: "%.2f", upLoss))%")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text("丟包率 \(String(format: "%.2f", report.packetLossPercent))% — \(report.packetLossMethod)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func statRow(_ title: String, _ stats: Stats, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(String(format: "中位 %.1f · p95 %.1f · 最大 %.1f %@", stats.median, stats.p95, stats.max, unit))
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("摘要").font(.title3.bold())
            statRow("下載（多流）", report.download, unit: "Mbps")
            statRow("上傳（多流）", report.upload, unit: "Mbps")
            if let single = report.singleDownload, single.count > 0 {
                statRow("下載（單流）", single, unit: "Mbps")
            }
            if let single = report.singleUpload, single.count > 0 {
                statRow("上傳（單流）", single, unit: "Mbps")
            }
            statRow("閒置延遲", report.idleLatency, unit: "ms")
            statRow("下載負載延遲", report.loadedDownloadLatency, unit: "ms")
            statRow("上傳負載延遲", report.loadedUploadLatency, unit: "ms")
            HStack {
                Text("抖動")
                Spacer()
                if let downJitter = report.loadedDownloadJitterMs, let upJitter = report.loadedUploadJitterMs {
                    Text(String(format: "閒置 %.1f · 下載負載 %.1f · 上傳負載 %.1f ms",
                                report.idleJitterMs, downJitter, upJitter))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                } else {
                    Text(String(format: "閒置 %.1f ms · 負載 %.1f ms", report.idleJitterMs, report.loadedJitterMs))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            HStack {
                Text("伺服器")
                Spacer()
                Text(serverText)
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
    }

    private var serverText: String {
        let city = report.environment.serverCity ?? ""
        let colo = report.environment.serverColo ?? ""
        let country = report.environment.serverCountry ?? ""
        let parts = [city, colo.isEmpty ? "" : "(\(colo))", country].filter { !$0.isEmpty }
        return parts.isEmpty ? "Cloudflare（位置未知）" : "Cloudflare \(parts.joined(separator: " "))"
    }

    private func seriesChart(samples: [Sample], value: KeyPath<Sample, Double>) -> some View {
        Chart {
            if let first = samples.first {
                RectangleMark(
                    xStart: .value("起", first.elapsed),
                    xEnd: .value("迄", first.elapsed + 3)
                )
                .foregroundStyle(Color.orange.opacity(0.15))
            }
            ForEach(samples) { sample in
                LineMark(
                    x: .value("秒", sample.elapsed),
                    y: .value("Mbps", sample[keyPath: value])
                )
                .foregroundStyle(chartColor)
            }
        }
        .chartXAxisLabel("秒")
        .chartYAxisLabel("Mbps")
        .frame(height: 160)
    }

    private var downloadChartSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("下載速率時間序列").font(.title3.bold())
            Text("橘色區為前 3 秒 ramp-up，不列入穩定段統計")
                .font(.caption)
                .foregroundStyle(.secondary)
            seriesChart(samples: downloadSamples, value: \.downloadMbps)
        }
    }

    private var uploadChartSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("上傳速率時間序列").font(.title3.bold())
            seriesChart(samples: uploadSamples, value: \.uploadMbps)
        }
    }

    private var latencyChartSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("延遲對比（ms）").font(.title3.bold())
            Chart(latencyBars) { bar in
                BarMark(
                    x: .value("情境", bar.scenario),
                    y: .value("ms", bar.value)
                )
                .foregroundStyle(by: .value("統計", bar.kind))
                .position(by: .value("統計", bar.kind))
            }
            .frame(height: 180)
        }
    }

    // MARK: - 連線建立時間（URLSessionTaskMetrics 拆解，單位 ms，多次任務平均）

    @ViewBuilder
    private var timingsSection: some View {
        if let timings = report.timings {
            VStack(alignment: .leading, spacing: 10) {
                Text("連線建立時間").font(.title3.bold())
                Text("由 URLSessionTaskMetrics 拆解：DNS 查詢／TCP 連線／TLS 握手／TTFB（請求送出至首 byte）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let t = timings.idle { timingBlock("閒置探針", t) }
                if let t = timings.singleDownload { timingBlock("單流下載", t) }
                if let t = timings.singleUpload { timingBlock("單流上傳", t) }
            }
        }
    }

    private func timingBlock(_ title: String, _ timing: TaskTiming) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(title)（\(timing.taskCount) 個任務平均）")
                .font(.subheadline.bold())
            HStack(spacing: 16) {
                timingItem("DNS", timing.dnsMs)
                timingItem("TCP", timing.tcpMs)
                timingItem("TLS", timing.tlsMs)
                timingItem("TTFB", timing.ttfbMs)
            }
            .font(.callout)
        }
    }

    private func timingItem(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value.map { String(format: "%.1f", $0) } ?? "—")
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var environmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("環境").font(.title3.bold())
            let env = report.environment
            envRow("裝置", env.deviceModel)
            envRow("系統", env.systemVersion)
            envRow("電信商", env.carrierName ?? "未知")
            envRow("無線技術", env.radioTechnology ?? "未知")
            envRow("連線類型", env.connectionType)
            if let proto = env.negotiatedProtocol {
                envRow("協商協定", proto)
            }
            envRow("電量", env.batteryLevelPercent.map { "\($0)%" } ?? "未知")
            envRow("熱狀態", "\(env.thermalStart) → \(env.thermalEnd)（最高 \(env.thermalMax)）")
        }
    }

    private func envRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).font(.callout)
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !exportFiles.isEmpty {
                ShareLink(items: exportFiles) {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                        Text("匯出（時間序列 CSV＋摘要 CSV／JSON）")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

struct HistoryView: View {
    @State private var reports: [TestReport] = []

    var body: some View {
        List {
            ForEach(reports) { report in
                NavigationLink {
                    ReportView(report: report)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(report.startTime, format: .dateTime.year().month().day().hour().minute())
                            .font(.subheadline.bold())
                        Text(String(format: "下載中位 %.0f Mbps · 上傳中位 %.0f Mbps · %.2f GB",
                                    report.download.median, report.upload.median, report.totalGB))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !report.completed {
                            Text("未完成")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    HistoryStore.delete(reports[index])
                }
                reports = HistoryStore.loadAll()
            }
        }
        .overlay {
            if reports.isEmpty {
                ContentUnavailableView("尚無紀錄", systemImage: "clock.arrow.circlepath",
                                       description: Text("完成一次測試後，報告會出現在這裡"))
            }
        }
        .navigationTitle("歷史紀錄")
        .onAppear { reports = HistoryStore.loadAll() }
    }
}
