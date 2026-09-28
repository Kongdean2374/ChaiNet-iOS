import SwiftUI
import SwiftData

struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \SessionRecord.startedAt, order: .reverse) private var records: [SessionRecord]
    @State private var modeFilter: TestMode?
    @State private var interfaceFilter: String?
    @State private var serverFilter: String?

    private var filtered: [SessionRecord] {
        records.filter { record in
            (modeFilter == nil || record.mode == modeFilter?.rawValue) &&
            (interfaceFilter == nil || record.result?.context.interface == interfaceFilter) &&
            (serverFilter == nil || record.result?.selectedServer?.id == serverFilter)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("模式", selection: $modeFilter) {
                    Text("全部").tag(TestMode?.none)
                    ForEach(TestMode.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
                }
                Picker("網路介面", selection: $interfaceFilter) {
                    Text("全部").tag(String?.none)
                    ForEach(Array(Set(records.compactMap { $0.result?.context.interface })).sorted(), id: \.self) { value in
                        Text(value).tag(Optional(value))
                    }
                }
                Picker("測試伺服器", selection: $serverFilter) {
                    Text("全部").tag(String?.none)
                    ForEach(Array(Set(records.compactMap { $0.result?.selectedServer?.id })).sorted(), id: \.self) { value in
                        Text(value).tag(Optional(value))
                    }
                }
                ForEach(filtered) { record in
                    NavigationLink(value: record.id) {
                        VStack(alignment: .leading) {
                            Text(TestMode(rawValue: record.mode)?.title ?? record.mode)
                            Text(record.startedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                            if let status = record.result?.status, status != .completed {
                                Text(status.title).font(.caption).foregroundStyle(.orange)
                            }
                            if record.isSimulated { Text("模擬資料").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }.onDelete { offsets in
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
    @State private var includeSensitiveNetworkInformation = false
    let id: UUID
    var body: some View {
        ScrollView {
            if let result = records.first(where: { $0.id == id })?.result {
                VStack(alignment: .leading, spacing: 18) {
                    Text(result.isSimulated ? "模擬測試" : "真實測試").font(.headline)
                    if result.status != .completed {
                        Text("狀態：\(result.status.title)；以下是中斷前收集的部分資料。")
                            .foregroundStyle(.orange)
                    }
                    Text("測速傳輸資料量：\(formatBytes(result.actualBytes))；時間：\(Int(result.actualDuration)) 秒")
                    Text("不含 HTTP/TLS 協定開銷及少量探測請求；不是電信帳單流量。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(result.networkEvents.indices, id: \.self) { index in
                        let event = result.networkEvents[index]
                        Text("\(Int(event.elapsed)) 秒：\(event.oldPath ?? "未知") → \(event.newPath ?? "未知")")
                            .foregroundStyle(.orange)
                    }
                    Text("預估：\(Int(result.estimate.minimumSeconds))～\(Int(result.estimate.maximumSeconds)) 秒")
                    if let download = result.downloadStatistics {
                        Text("下載平均 \(Int(download.meanMbps)) Mbps，P95 \(Int(download.p95Mbps)) Mbps，連續 3 秒 \(Int(download.threeSecondSustainedMbps ?? 0)) Mbps")
                    }
                    if let upload = result.uploadStatistics {
                        Text("上傳平均 \(Int(upload.meanMbps)) Mbps，P95 \(Int(upload.p95Mbps)) Mbps，連續 3 秒 \(Int(upload.threeSecondSustainedMbps ?? 0)) Mbps")
                    }
                    if !result.serverDiscovery.isEmpty {
                        GroupBox("伺服器探測") {
                            ForEach(result.serverDiscovery, id: \.server.id) { item in
                                Text("\(item.server.name)：\(item.successful)/\(item.attempted) 成功，RTT \(item.medianRTTMilliseconds.map { Int($0).description } ?? "unavailable") ms")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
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
                            finding("語音聊天", analysis.voiceChat)
                            finding("串流", analysis.streaming)
                            finding("雲端遊戲", analysis.cloudGaming)
                            finding("大型下載", analysis.largeDownload)
                            finding("大型上傳", analysis.largeUpload)
                            finding("上傳負載延遲", analysis.uploadCongestion)
                        }
                    }
                    if let baseline = HistoricalBaselineEngine.compare(current: result, history: records.compactMap(\.result)) {
                        GroupBox("同網路歷史比較（\(baseline.matchingSessions) 次）") {
                            VStack(alignment: .leading) {
                                Text("下載：\(baseline.downloadDeviationPercent.formatted(.number.precision(.fractionLength(1))))%")
                                Text("上傳：\(baseline.uploadDeviationPercent.formatted(.number.precision(.fractionLength(1))))%")
                                Text("延遲：\(baseline.latencyDeviationPercent.formatted(.number.precision(.fractionLength(1))))%")
                                Text("網路匹配可信度：\(Int(baseline.profileConfidence * 100))%")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Text("網路識別資訊不足或相符測試少於三次，暫無可信的歷史基準。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !result.downloadSamples.isEmpty { ThroughputChart(title: "下載", samples: result.downloadSamples, networkEvents: result.networkEvents) }
                    if !result.uploadSamples.isEmpty { ThroughputChart(title: "上傳", samples: result.uploadSamples, networkEvents: result.networkEvents) }
                    if !result.latencySamples.isEmpty { LatencyChart(title: "閒置 HTTP 延遲", samples: result.latencySamples) }
                    if !result.downloadLoadedLatencySamples.isEmpty { LatencyChart(title: "下載負載延遲", samples: result.downloadLoadedLatencySamples) }
                    if !result.uploadLoadedLatencySamples.isEmpty { LatencyChart(title: "上傳負載延遲", samples: result.uploadLoadedLatencySamples) }
                    ForEach(result.serverComparisons, id: \.server.id) { comparison in
                        GroupBox("比較節點：\(comparison.server.name)") {
                            VStack(alignment: .leading) {
                                Text("下載平均 \(Int(StatisticsEngine.mean(comparison.downloadSamples.map(\.mbps)))) Mbps")
                                Text("上傳平均 \(Int(StatisticsEngine.mean(comparison.uploadSamples.map(\.mbps)))) Mbps")
                                ThroughputChart(title: "\(comparison.server.name) 下載", samples: comparison.downloadSamples)
                                ThroughputChart(title: "\(comparison.server.name) 上傳", samples: comparison.uploadSamples)
                            }
                        }
                    }
                    Toggle("匯出敏感網路資訊", isOn: $includeSensitiveNetworkInformation)
                    ShareLink("匯出 JSON", item: ExportEngine.file(result, includeSensitive: includeSensitiveNetworkInformation))
                    ShareLink("匯出 Raw CSV", item: ExportEngine.csvFile(result))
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
    static func file(_ result: SessionResult, includeSensitive: Bool = false) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ChaiNet-\(result.id)-\(includeSensitive ? "full" : "redacted").json")
        var export = result
        if !includeSensitive {
            export.context.publicIPv4 = nil
            export.context.publicIPv6 = nil
            export.context.ssid = nil
            export.httpMetrics = export.httpMetrics.map { item in
                var metric = item
                metric.localAddress = nil
                metric.remoteAddress = nil
                return metric
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(export) { try? data.write(to: url, options: .atomic) }
        return url
    }

    static func csvFile(_ result: SessionResult) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ChaiNet-\(result.id)-raw.csv")
        var rows = ["kind,elapsed_seconds,throughput_mbps,bytes,streams,http_latency_ms"]
        for value in result.latencySamples {
            rows.append("idle_latency,\(value.elapsed),,,,\(value.milliseconds.map { String($0) } ?? "")")
        }
        for value in result.downloadLoadedLatencySamples {
            rows.append("download_loaded_latency,\(value.elapsed),,,,\(value.milliseconds.map { String($0) } ?? "")")
        }
        for value in result.uploadLoadedLatencySamples {
            rows.append("upload_loaded_latency,\(value.elapsed),,,,\(value.milliseconds.map { String($0) } ?? "")")
        }
        for value in result.downloadSamples {
            rows.append("download,\(value.elapsed),\(value.mbps),\(value.bytes),\(value.activeStreams),")
        }
        for value in result.uploadSamples {
            rows.append("upload,\(value.elapsed),\(value.mbps),\(value.bytes),\(value.activeStreams),")
        }
        try? rows.joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
