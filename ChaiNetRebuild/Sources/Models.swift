import Foundation

/// 量測階段。rawValue 用於 CSV 的 phase 欄位。
enum TestPhase: String, Codable, CaseIterable {
    case idle = "Idle"
    case singleDownload = "SingleDownload"
    case singleUpload = "SingleUpload"
    case download = "Download"
    case upload = "Upload"

    var displayName: String {
        switch self {
        case .idle: return "閒置延遲"
        case .singleDownload: return "單流下載"
        case .singleUpload: return "單流上傳"
        case .download: return "下載飽和"
        case .upload: return "上傳飽和"
        }
    }

    /// 流程中的順序（即時畫面的階段指示用）
    var order: Int {
        switch self {
        case .idle: return 0
        case .singleDownload: return 1
        case .singleUpload: return 2
        case .download: return 3
        case .upload: return 4
        }
    }
}

/// 一筆時間序列取樣（取樣間隔 250ms）。
struct Sample: Codable, Identifiable {
    var id: UUID = UUID()
    /// 自測試開始起算的秒數
    var elapsed: Double
    var timestamp: Date
    var phase: TestPhase
    var downloadMbps: Double
    var uploadMbps: Double
    /// 取樣當下最新一筆探針 RTT（毫秒），尚無探針結果時為 nil
    var latencyMs: Double?
    /// 取樣當下目前階段的抖動（毫秒）
    var jitterMs: Double?
    /// 累計傳輸量（下載+上傳，bytes）
    var bytesTransferred: Int64
    /// 是否落在該飽和階段的前 3 秒 ramp-up 區間
    var isRampUp: Bool

    /// 即時圖表用的作用中速率（下載階段取下載、上傳階段取上傳）
    var activeRate: Double { max(downloadMbps, uploadMbps) }
}

/// 統計摘要：平均／中位數／p5／p95／最大值，禁止只給單一平均數。
struct Stats: Codable {
    var count: Int
    var mean: Double
    var median: Double
    var p5: Double
    var p95: Double
    var max: Double

    static let empty = Stats(count: 0, mean: 0, median: 0, p5: 0, p95: 0, max: 0)

    static func from(_ values: [Double]) -> Stats {
        guard !values.isEmpty else { return .empty }
        let sorted = values.sorted()
        func percentile(_ p: Double) -> Double {
            if sorted.count == 1 { return sorted[0] }
            let rank = p / 100.0 * Double(sorted.count - 1)
            let lo = Int(rank.rounded(.down))
            let hi = min(lo + 1, sorted.count - 1)
            let frac = rank - Double(lo)
            return sorted[lo] * (1 - frac) + sorted[hi] * frac
        }
        return Stats(
            count: values.count,
            mean: values.reduce(0, +) / Double(values.count),
            median: percentile(50),
            p5: percentile(5),
            p95: percentile(95),
            max: sorted.last ?? 0
        )
    }
}

/// 即時折線圖的單一資料點（已經過降採樣，點數有上限）。
struct LiveChartPoint: Identifiable {
    var elapsed: Double
    var rate: Double
    var id: Double { elapsed }
}

/// 由 URLSessionTaskMetrics 拆解的連線建立時間（毫秒），為多次任務的平均。
struct TaskTiming: Codable {
    /// 納入統計的任務（transaction）數
    var taskCount: Int
    var dnsMs: Double?
    var tcpMs: Double?
    var tlsMs: Double?
    /// 請求送出到收到回應第一個 byte（requestStart → responseStart）
    var ttfbMs: Double?
    var totalMs: Double?
    /// 實際協商的傳輸協定顯示名（HTTP/2、HTTP/3…）
    var negotiatedProtocol: String?
}

/// 各階段的連線建立時間拆解（閒置探針、單流下載、單流上傳）。
struct PhaseTimings: Codable {
    var idle: TaskTiming?
    var singleDownload: TaskTiming?
    var singleUpload: TaskTiming?
}

/// 測試當下的環境資訊（僅使用 iOS 公開 API；不含任何射頻參數）。
struct EnvironmentInfo: Codable {
    var deviceModel: String
    var systemVersion: String
    var carrierName: String?
    var radioTechnology: String?
    /// 行動網路 / Wi-Fi / 有線網路 / 其他 / 未知
    var connectionType: String
    var batteryLevelPercent: Int?
    var thermalStart: String
    var thermalEnd: String
    var thermalMax: String
    var serverColo: String?
    var serverCity: String?
    var serverCountry: String?
    /// v2 新增：實際協商的傳輸協定（由 task metrics 取得）。Optional 以相容 v1 歷史紀錄。
    var negotiatedProtocol: String? = nil
}

/// 一次完整（或中途取消）的測試報告。
struct TestReport: Codable, Identifiable {
    var id: UUID
    var startTime: Date
    var endTime: Date
    /// 是否完整跑完所有階段（中途取消為 false）
    var completed: Bool
    var environment: EnvironmentInfo
    /// 下載穩定段（排除 ramp-up）速率統計，單位 Mbps
    var download: Stats
    /// 上傳穩定段（排除 ramp-up）速率統計，單位 Mbps
    var upload: Stats
    var idleLatency: Stats
    var loadedDownloadLatency: Stats
    var loadedUploadLatency: Stats
    var idleJitterMs: Double
    var loadedJitterMs: Double
    /// 丟包率（%）。本版為 TCP 探針估算，方法標示於 packetLossMethod。
    var packetLossPercent: Double
    var packetLossMethod: String
    var totalBytes: Int64
    var durationSeconds: Double
    var downloadSaturated: Bool
    var uploadSaturated: Bool
    /// 測試期間熱狀態曾達 serious 以上
    var thermalWarning: Bool
    var samples: [Sample]

    // MARK: - v2 新增欄位（全部 Optional，確保 v1 歷史紀錄 JSON 仍可解碼）

    /// 單流下載（1 條連線）穩定段速率統計，單位 Mbps
    var singleDownload: Stats? = nil
    /// 單流上傳（1 條連線）穩定段速率統計，單位 Mbps
    var singleUpload: Stats? = nil
    /// 下載負載期間的抖動（v1 只有合併值 loadedJitterMs）
    var loadedDownloadJitterMs: Double? = nil
    /// 上傳負載期間的抖動
    var loadedUploadJitterMs: Double? = nil
    /// 下載負載期間的丟包估算（%），方法同 packetLossMethod
    var packetLossDownloadPercent: Double? = nil
    /// 上傳負載期間的丟包估算（%）
    var packetLossUploadPercent: Double? = nil
    /// 連線建立時間拆解（DNS／TCP／TLS／TTFB）
    var timings: PhaseTimings? = nil

    var totalGB: Double { Double(totalBytes) / 1_000_000_000.0 }
}

extension ProcessInfo.ThermalState {
    var label: String {
        switch self {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    var severity: Int {
        switch self {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        @unknown default: return 0
        }
    }
}
