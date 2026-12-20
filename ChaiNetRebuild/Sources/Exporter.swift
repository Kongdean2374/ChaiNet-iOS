import Foundation

/// 匯出用摘要（不含時間序列本體，僅筆數）。
struct ReportSummary: Codable {
    var id: UUID
    var startTime: Date
    var endTime: Date
    var completed: Bool
    var environment: EnvironmentInfo
    var download: Stats
    var upload: Stats
    var idleLatency: Stats
    var loadedDownloadLatency: Stats
    var loadedUploadLatency: Stats
    var idleJitterMs: Double
    var loadedJitterMs: Double
    var packetLossPercent: Double
    var packetLossMethod: String
    var totalBytes: Int64
    var totalGB: Double
    var durationSeconds: Double
    var downloadSaturated: Bool
    var uploadSaturated: Bool
    var thermalWarning: Bool
    var sampleCount: Int
    // v2 新增（Optional，相容 v1 報告）
    var singleDownload: Stats?
    var singleUpload: Stats?
    var loadedDownloadJitterMs: Double?
    var loadedUploadJitterMs: Double?
    var packetLossDownloadPercent: Double?
    var packetLossUploadPercent: Double?
    var timings: PhaseTimings?

    init(_ report: TestReport) {
        id = report.id
        startTime = report.startTime
        endTime = report.endTime
        completed = report.completed
        environment = report.environment
        download = report.download
        upload = report.upload
        idleLatency = report.idleLatency
        loadedDownloadLatency = report.loadedDownloadLatency
        loadedUploadLatency = report.loadedUploadLatency
        idleJitterMs = report.idleJitterMs
        loadedJitterMs = report.loadedJitterMs
        packetLossPercent = report.packetLossPercent
        packetLossMethod = report.packetLossMethod
        totalBytes = report.totalBytes
        totalGB = report.totalGB
        durationSeconds = report.durationSeconds
        downloadSaturated = report.downloadSaturated
        uploadSaturated = report.uploadSaturated
        thermalWarning = report.thermalWarning
        sampleCount = report.samples.count
        singleDownload = report.singleDownload
        singleUpload = report.singleUpload
        loadedDownloadJitterMs = report.loadedDownloadJitterMs
        loadedUploadJitterMs = report.loadedUploadJitterMs
        packetLossDownloadPercent = report.packetLossDownloadPercent
        packetLossUploadPercent = report.packetLossUploadPercent
        timings = report.timings
    }
}

enum Exporter {
    private static func f(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private static func opt(_ value: Double?) -> String {
        guard let value else { return "" }
        return f(value)
    }

    /// 時間序列 CSV：timestamp, phase, download_mbps, upload_mbps, latency_ms, jitter_ms, bytes_transferred
    static func timeSeriesCSV(_ report: TestReport) -> String {
        let iso = ISO8601DateFormatter()
        var lines = ["timestamp,phase,download_mbps,upload_mbps,latency_ms,jitter_ms,bytes_transferred"]
        for sample in report.samples {
            lines.append([
                iso.string(from: sample.timestamp),
                sample.phase.rawValue,
                f(sample.downloadMbps),
                f(sample.uploadMbps),
                opt(sample.latencyMs),
                opt(sample.jitterMs),
                String(sample.bytesTransferred),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    /// 摘要 CSV（key,value 兩欄，含第六節全部摘要數據與環境資訊）。
    static func summaryCSV(_ report: TestReport) -> String {
        let iso = ISO8601DateFormatter()
        let env = report.environment
        var rows: [(String, String)] = []
        func add(_ key: String, _ value: String) { rows.append((key, value)) }
        func stats(_ prefix: String, _ s: Stats) {
            add("\(prefix)_mean", f(s.mean))
            add("\(prefix)_median", f(s.median))
            add("\(prefix)_p5", f(s.p5))
            add("\(prefix)_p95", f(s.p95))
            add("\(prefix)_max", f(s.max))
            add("\(prefix)_count", String(s.count))
        }
        func timing(_ prefix: String, _ t: TaskTiming?) {
            guard let t else { return }
            add("\(prefix)_task_count", String(t.taskCount))
            add("\(prefix)_dns_ms", opt(t.dnsMs))
            add("\(prefix)_tcp_ms", opt(t.tcpMs))
            add("\(prefix)_tls_ms", opt(t.tlsMs))
            add("\(prefix)_ttfb_ms", opt(t.ttfbMs))
            add("\(prefix)_total_ms", opt(t.totalMs))
            add("\(prefix)_protocol", t.negotiatedProtocol ?? "")
        }
        add("start_time", iso.string(from: report.startTime))
        add("end_time", iso.string(from: report.endTime))
        add("completed", report.completed ? "true" : "false")
        stats("download_mbps", report.download)
        stats("upload_mbps", report.upload)
        if let single = report.singleDownload { stats("single_download_mbps", single) }
        if let single = report.singleUpload { stats("single_upload_mbps", single) }
        stats("idle_latency_ms", report.idleLatency)
        stats("loaded_download_latency_ms", report.loadedDownloadLatency)
        stats("loaded_upload_latency_ms", report.loadedUploadLatency)
        add("idle_jitter_ms", f(report.idleJitterMs))
        add("loaded_jitter_ms", f(report.loadedJitterMs))
        if let v = report.loadedDownloadJitterMs { add("loaded_download_jitter_ms", f(v)) }
        if let v = report.loadedUploadJitterMs { add("loaded_upload_jitter_ms", f(v)) }
        add("packet_loss_percent", f(report.packetLossPercent))
        if let v = report.packetLossDownloadPercent { add("packet_loss_download_percent", f(v)) }
        if let v = report.packetLossUploadPercent { add("packet_loss_upload_percent", f(v)) }
        add("packet_loss_method", report.packetLossMethod)
        timing("timing_idle", report.timings?.idle)
        timing("timing_single_download", report.timings?.singleDownload)
        timing("timing_single_upload", report.timings?.singleUpload)
        add("total_bytes", String(report.totalBytes))
        add("total_gb", f(report.totalGB))
        add("duration_seconds", f(report.durationSeconds))
        add("download_saturated", report.downloadSaturated ? "true" : "false")
        add("upload_saturated", report.uploadSaturated ? "true" : "false")
        add("thermal_warning", report.thermalWarning ? "true" : "false")
        add("device_model", env.deviceModel)
        add("system_version", env.systemVersion)
        add("carrier", env.carrierName ?? "")
        add("radio_technology", env.radioTechnology ?? "")
        add("connection_type", env.connectionType)
        add("battery_level_percent", env.batteryLevelPercent.map { String($0) } ?? "")
        add("thermal_start", env.thermalStart)
        add("thermal_end", env.thermalEnd)
        add("thermal_max", env.thermalMax)
        add("server_colo", env.serverColo ?? "")
        add("server_city", env.serverCity ?? "")
        add("server_country", env.serverCountry ?? "")
        add("negotiated_protocol", env.negotiatedProtocol ?? "")
        add("sample_count", String(report.samples.count))

        var lines = ["key,value"]
        for (key, value) in rows {
            lines.append("\(key),\(csvEscape(value))")
        }
        return lines.joined(separator: "\n")
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func summaryJSON(_ report: TestReport) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(ReportSummary(report))) ?? Data()
    }

    /// 產生三個匯出檔（時間序列 CSV、摘要 CSV、摘要 JSON）到暫存目錄，回傳檔案 URL 供分享面板使用。
    /// 命名：chainet-YYYYMMDD-HHmmss.csv；摘要檔加 -summary。
    static func writeExportFiles(_ report: TestReport) -> [URL] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "chainet-\(formatter.string(from: report.startTime))"
        let dir = FileManager.default.temporaryDirectory
        var urls: [URL] = []

        let seriesURL = dir.appendingPathComponent("\(base).csv")
        if (try? timeSeriesCSV(report).write(to: seriesURL, atomically: true, encoding: .utf8)) != nil {
            urls.append(seriesURL)
        }
        let summaryCSVURL = dir.appendingPathComponent("\(base)-summary.csv")
        if (try? summaryCSV(report).write(to: summaryCSVURL, atomically: true, encoding: .utf8)) != nil {
            urls.append(summaryCSVURL)
        }
        let summaryJSONURL = dir.appendingPathComponent("\(base)-summary.json")
        if (try? summaryJSON(report).write(to: summaryJSONURL, options: .atomic)) != nil {
            urls.append(summaryJSONURL)
        }
        return urls
    }
}
