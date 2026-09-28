import SwiftUI
import SwiftData

struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \SessionRecord.startedAt, order: .reverse) private var records: [SessionRecord]
    @State private var modeFilter: TestMode?

    var body: some View {
        NavigationStack {
            List {
                Picker("模式", selection: $modeFilter) {
                    Text("全部").tag(TestMode?.none)
                    ForEach(TestMode.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
                }
                ForEach(records.filter { modeFilter == nil || $0.mode == modeFilter?.rawValue }) { record in
                    NavigationLink(value: record.id) {
                        VStack(alignment: .leading) {
                            Text(TestMode(rawValue: record.mode)?.title ?? record.mode)
                            Text(record.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                            if record.isSimulated { Text("模擬資料").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }.onDelete { offsets in
                    let filtered = records.filter { modeFilter == nil || $0.mode == modeFilter?.rawValue }
                    for offset in offsets { context.delete(filtered[offset]) }
                    try? context.save()
                }
            }
            .navigationTitle("歷史紀錄")
            .navigationDestination(for: UUID.self) { id in HistoryDetailView(id: id) }
        }
    }
}

struct HistoryDetailView: View {
    @Query private var records: [SessionRecord]
    let id: UUID
    var body: some View {
        ScrollView {
            if let result = records.first(where: { $0.id == id })?.result {
                VStack(alignment: .leading, spacing: 18) {
                    Text(result.isSimulated ? "模擬測試" : "真實測試").font(.headline)
                    Text("流量：\(formatBytes(result.actualBytes))；時間：\(Int(result.actualDuration)) 秒")
                    Text("預估：\(Int(result.estimate.minimumSeconds))～\(Int(result.estimate.maximumSeconds)) 秒")
                    Text("HTTP 延遲：\(Int(StatisticsEngine.median(result.latencySamples.compactMap(\.milliseconds)))) ms")
                    if !result.downloadLoadedLatencySamples.isEmpty {
                        Text("下載負載延遲：\(Int(StatisticsEngine.median(result.downloadLoadedLatencySamples.compactMap(\.milliseconds)))) ms")
                    }
                    if !result.uploadLoadedLatencySamples.isEmpty {
                        Text("上傳負載延遲：\(Int(StatisticsEngine.median(result.uploadLoadedLatencySamples.compactMap(\.milliseconds)))) ms")
                    }
                    if let dns = result.httpMetrics.compactMap(\.dnsMilliseconds).first {
                        Text("DNS：\(dns.formatted(.number.precision(.fractionLength(1)))) ms")
                    } else {
                        Text("DNS：unavailable（連線可能重用或系統快取）").foregroundStyle(.secondary)
                    }
                    if let protocolName = result.httpMetrics.compactMap(\.networkProtocol).first {
                        Text("協定：\(protocolName)")
                    }
                    let analysis = AnalysisEngine.analyze(result)
                    GroupBox("網路分析") {
                        VStack(alignment: .leading, spacing: 8) {
                            finding("整體", analysis.overall)
                            finding("遊戲", analysis.gaming)
                            finding("串流", analysis.streaming)
                            finding("大型下載", analysis.largeDownload)
                        }
                    }
                    if !result.downloadSamples.isEmpty { ThroughputChart(title: "下載", samples: result.downloadSamples) }
                    if !result.uploadSamples.isEmpty { ThroughputChart(title: "上傳", samples: result.uploadSamples) }
                    if !result.latencySamples.isEmpty { LatencyChart(title: "閒置 HTTP 延遲", samples: result.latencySamples) }
                    if !result.downloadLoadedLatencySamples.isEmpty { LatencyChart(title: "下載負載延遲", samples: result.downloadLoadedLatencySamples) }
                    if !result.uploadLoadedLatencySamples.isEmpty { LatencyChart(title: "上傳負載延遲", samples: result.uploadLoadedLatencySamples) }
                    ShareLink("匯出 JSON", item: ExportEngine.file(result))
                }.padding()
            } else { ContentUnavailableView("紀錄不存在", systemImage: "exclamationmark.circle") }
        }.navigationTitle("測試結果")
    }

    private func finding(_ title: String, _ value: QualityFinding) -> some View {
        VStack(alignment: .leading) {
            Text("\(title)：\(value.result)").bold()
            Text(value.reason).font(.caption)
            Text("可信度 \(Int(value.confidence * 100))%").font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ExportEngine {
    static func file(_ result: SessionResult) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ChaiNet-\(result.id).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: url, options: .atomic) }
        return url
    }
}
