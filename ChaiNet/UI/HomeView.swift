import SwiftUI
import SwiftData
import Charts

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var coordinator = MeasurementCoordinator()
    @State private var selectedMode: TestMode = .quick
    @State private var configuredDuration = 40
    @State private var configuredMaxStreams = 16
    @State private var preflightDownloadMbps: Double?
    @AppStorage("serverManifestURL") private var serverManifestURL = ""

    private var selectedPolicy: TestPolicy {
        var policy = TestPolicy.forMode(selectedMode)
        if selectedMode == .stress || selectedMode == .custom {
            policy.minimumDuration = min(policy.minimumDuration, Double(configuredDuration))
            policy.targetDuration = Double(configuredDuration)
            policy.maximumDuration = Double(configuredDuration + 20)
            policy.maxStreams = configuredMaxStreams
        }
        return policy
    }

    var body: some View {
        TabView {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("ChaiNet").font(.largeTitle.bold())
                        Picker("測試模式", selection: $selectedMode) {
                            ForEach(TestMode.allCases) { mode in Text(mode.title).tag(mode) }
                        }.pickerStyle(.menu)
                        TextField("額外伺服器清單 HTTPS URL（選填）", text: $serverManifestURL)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                        if selectedMode == .multiServer && serverManifestURL.isEmpty {
                            Text("多伺服器比較需要至少兩個可探測節點；目前內建只有一個。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if selectedMode == .stress || selectedMode == .custom {
                            Stepper("每方向目標：\(configuredDuration) 秒", value: $configuredDuration, in: 10...180, step: 5)
                            Stepper("最多 \(configuredMaxStreams) 條連線", value: $configuredMaxStreams, in: 1...32)
                        }
                        let estimate = EstimateEngine.estimate(mode: selectedMode, policy: selectedPolicy,
                                                               preflightDownloadMbps: preflightDownloadMbps)
                        GroupBox("測試前預估") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("時間 \(Int(estimate.minimumSeconds))～\(Int(estimate.maximumSeconds)) 秒")
                                Text("流量 \(formatBytes(estimate.minimumBytes))～\(formatBytes(estimate.maximumBytes))")
                                Text(estimate.throughputSource).font(.caption).foregroundStyle(.secondary)
                                if let preflightDownloadMbps {
                                    Text("預探測約 \(Int(preflightDownloadMbps)) Mbps；正式測速可能不同。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text("高速連線實際使用量可能超出估計。").font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if coordinator.isRunning {
                            VStack(alignment: .leading) {
                                Text("目前階段：\(coordinator.stage.title)")
                                if let server = coordinator.currentServer { Text("伺服器：\(server.name)") }
                                Text("測速傳輸資料量：\(formatBytes(coordinator.currentBytes))")
                                if let transition = coordinator.networkEvents.last {
                                    Text("網路切換：\(transition.oldPath ?? "未知") → \(transition.newPath ?? "未知")")
                                        .foregroundStyle(.orange)
                                }
                                if let confidence = coordinator.assessment {
                                    Text("量測可信度：\(confidence.state.rawValue) (\(Int(confidence.score)))")
                                }
                            }
                            Button(coordinator.stage == .cancelled ? "取消中…" : "取消測試", role: .destructive) { coordinator.cancel() }
                                .disabled(coordinator.stage == .cancelled)
                                .buttonStyle(.bordered)
                        } else {
                            Button("開始測試") {
                                coordinator.start(mode: selectedMode, context: modelContext,
                                                  policy: selectedPolicy,
                                                  preflightDownloadMbps: preflightDownloadMbps,
                                                  provider: LiveMeasurementProvider(manifestURL: URL(string: serverManifestURL)))
                            }
                                .buttonStyle(.borderedProminent)
                        }
                        if let error = coordinator.errorMessage { Text(error).foregroundStyle(.red) }
                        if !coordinator.downloadSamples.isEmpty {
                            ThroughputChart(title: "下載", samples: coordinator.downloadSamples, networkEvents: coordinator.networkEvents)
                        }
                        if !coordinator.uploadSamples.isEmpty {
                            ThroughputChart(title: "上傳", samples: coordinator.uploadSamples, networkEvents: coordinator.networkEvents)
                        }
                        if !coordinator.latencySamples.isEmpty {
                            LatencyChart(title: "閒置 HTTP 延遲", samples: coordinator.latencySamples)
                        }
                        if !coordinator.downloadLoadedLatencySamples.isEmpty {
                            LatencyChart(title: "下載負載延遲", samples: coordinator.downloadLoadedLatencySamples)
                        }
                        if !coordinator.uploadLoadedLatencySamples.isEmpty {
                            LatencyChart(title: "上傳負載延遲", samples: coordinator.uploadLoadedLatencySamples)
                        }
                        if let result = coordinator.result {
                            NavigationLink("查看結果", value: result.id)
                        }
                    }.padding()
                }
                .navigationDestination(for: UUID.self) { id in HistoryDetailView(id: id) }
            }.tabItem { Label("測試", systemImage: "speedometer") }
            HistoryView().tabItem { Label("歷史", systemImage: "clock.arrow.circlepath") }
        }
        .onChange(of: scenePhase) { _, value in
            if value == .background && coordinator.isRunning { coordinator.cancel() }
        }
        .task { preflightDownloadMbps = await BandwidthPreflightEngine().probe() }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ThroughputChart: View {
    let title: String
    let samples: [ThroughputSample]
    var networkEvents: [NetworkEvent] = []
    @State private var scale = ChartScaleEngine()
    @State private var range: ClosedRange<Double> = 0...10
    var body: some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            Chart {
                ForEach(samples) { sample in
                    LineMark(x: .value("秒", sample.elapsed), y: .value("Mbps", sample.mbps))
                }
                ForEach(networkEvents.indices, id: \.self) { index in
                    RuleMark(x: .value("切換", networkEvents[index].elapsed))
                        .foregroundStyle(.orange)
                }
            }
            .chartXScale(domain: 0...max(1, samples.last?.elapsed ?? 1))
            .chartYScale(domain: range)
            .frame(height: 180)
        }
        .overlay(alignment: .bottomTrailing) {
            if !networkEvents.isEmpty {
                Label("網路切換 \(networkEvents.count) 次", systemImage: "arrow.triangle.branch")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .onAppear { refreshScale() }
        .onChange(of: samples.count) { _, _ in refreshScale() }
    }

    private func refreshScale() {
        range = scale.update(values: samples.map(\.mbps), elapsed: samples.last?.elapsed ?? 0, startAtZero: true)
    }
}

struct LatencyChart: View {
    let title: String
    let samples: [LatencySample]
    @State private var scale = ChartScaleEngine()
    @State private var range: ClosedRange<Double> = 0...100
    var body: some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            Chart(samples) { sample in
                if let ms = sample.milliseconds {
                    LineMark(x: .value("秒", sample.elapsed), y: .value("ms", ms))
                }
            }
            .chartXScale(domain: 0...max(1, samples.last?.elapsed ?? 1))
            .chartYScale(domain: range)
            .frame(height: 150)
        }
        .onAppear { refreshScale() }
        .onChange(of: samples.count) { _, _ in refreshScale() }
    }

    private func refreshScale() {
        range = scale.update(values: samples.compactMap(\.milliseconds), elapsed: samples.last?.elapsed ?? 0, startAtZero: false)
    }
}
