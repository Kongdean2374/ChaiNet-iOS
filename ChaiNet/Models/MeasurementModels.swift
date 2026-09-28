import Foundation

enum TestMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case quick, full, advanced, gaming, stress, multiServer, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quick: "快速測試"
        case .full: "完整測試"
        case .advanced: "詳細測試"
        case .gaming: "遊戲網路"
        case .stress: "壓力測試"
        case .multiServer: "多伺服器"
        case .custom: "自訂測試"
        }
    }
}

enum MeasurementStage: String, Codable, Sendable {
    case idle, discovery, latency, download, upload, loadedLatency, analysis, completed, cancelled, failed
    var title: String {
        switch self {
        case .idle: "待命"
        case .discovery: "搜尋伺服器"
        case .latency: "延遲"
        case .download: "下載"
        case .upload: "上傳"
        case .loadedLatency: "負載延遲"
        case .analysis: "分析"
        case .completed: "完成"
        case .cancelled: "已取消"
        case .failed: "失敗"
        }
    }
}

struct TestPolicy: Codable, Equatable, Sendable {
    var minimumDuration: Double
    var targetDuration: Double
    var maximumDuration: Double
    var extensionStep: Double
    var minSamples: Int
    var stabilityWindow: Double
    var reliabilityTarget: Double
    var sampleInterval: Double = 0.2
    var minStreams: Int = 1
    var maxStreams: Int = 16
    var throughputGainThreshold: Double = 0.08

    static func forMode(_ mode: TestMode) -> TestPolicy {
        switch mode {
        case .quick: TestPolicy(minimumDuration: 8, targetDuration: 12, maximumDuration: 18, extensionStep: 2, minSamples: 24, stabilityWindow: 3, reliabilityTarget: 78)
        case .full, .gaming: TestPolicy(minimumDuration: 12, targetDuration: 18, maximumDuration: 30, extensionStep: 3, minSamples: 40, stabilityWindow: 4, reliabilityTarget: 84)
        case .advanced, .multiServer, .custom: TestPolicy(minimumDuration: 18, targetDuration: 25, maximumDuration: 40, extensionStep: 3, minSamples: 60, stabilityWindow: 5, reliabilityTarget: 88)
        case .stress: TestPolicy(minimumDuration: 25, targetDuration: 40, maximumDuration: 90, extensionStep: 3, minSamples: 80, stabilityWindow: 5, reliabilityTarget: 85)
        }
    }
}

struct ThroughputSample: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var elapsed: Double
    var mbps: Double
    var bytes: Int64
    var activeStreams: Int
    var intervalSeconds: Double = 0.2

    enum CodingKeys: String, CodingKey { case id, elapsed, mbps, bytes, activeStreams, intervalSeconds }

    init(id: UUID = UUID(), elapsed: Double, mbps: Double, bytes: Int64,
         activeStreams: Int, intervalSeconds: Double = 0.2) {
        self.id = id; self.elapsed = elapsed; self.mbps = mbps
        self.bytes = bytes; self.activeStreams = activeStreams; self.intervalSeconds = intervalSeconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        elapsed = try values.decode(Double.self, forKey: .elapsed)
        mbps = try values.decode(Double.self, forKey: .mbps)
        bytes = try values.decode(Int64.self, forKey: .bytes)
        activeStreams = try values.decode(Int.self, forKey: .activeStreams)
        intervalSeconds = try values.decodeIfPresent(Double.self, forKey: .intervalSeconds) ?? 0.2
    }
}

struct ThroughputStatistics: Codable, Sendable {
    var meanMbps: Double
    var medianMbps: Double
    var peakMbps: Double
    var p10Mbps: Double
    var p90Mbps: Double
    var p95Mbps: Double
    var oneSecondSustainedMbps: Double?
    var threeSecondSustainedMbps: Double?
    var fiveSecondSustainedMbps: Double?
    var lowestOneSecondMbps: Double?
    var transferredBytes: Int64
    var durationSeconds: Double
    var standardDeviationMbps: Double
    var coefficientOfVariation: Double
    var rampUpSeconds: Double?
}

struct LatencySample: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var elapsed: Double
    var milliseconds: Double?
}

enum ReliabilityState: String, Codable, Sendable {
    case excellent, good, acceptable, unstable, insufficient
}

struct ReliabilityAssessment: Codable, Sendable {
    var score: Double
    var state: ReliabilityState
    var reasons: [String]
    var sampleCount: Int
    var coefficientOfVariation: Double
}

struct Estimate: Codable, Sendable {
    var minimumSeconds: Double
    var expectedSeconds: Double
    var maximumSeconds: Double
    var minimumBytes: Int64
    var expectedBytes: Int64
    var maximumBytes: Int64
    var throughputSource: String
}

struct NetworkSnapshot: Codable, Sendable {
    var capturedAt: Date
    var interface: String?
    var expensive: Bool?
    var constrained: Bool?
    var publicIPv4: String?
    var publicIPv6: String?
    var ssid: String?
    var note: String = "部分網路識別資訊需系統授權，無法取得時標示 unavailable。"
}

struct ServerDescriptor: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var city: String
    var provider: String
    var downloadEndpoint: URL?
    var uploadEndpoint: URL?
    var pingEndpoint: URL?
}

struct ServerProbeResult: Codable, Sendable {
    var server: ServerDescriptor
    var attempted: Int
    var successful: Int
    var medianRTTMilliseconds: Double?
    var jitterMilliseconds: Double?
    var score: Double
}

struct ServerComparison: Codable, Sendable {
    var server: ServerDescriptor
    var downloadSamples: [ThroughputSample]
    var uploadSamples: [ThroughputSample]
    var downloadStatistics: ThroughputStatistics?
    var uploadStatistics: ThroughputStatistics?
    var downloadLoadedLatencySamples: [LatencySample]
    var uploadLoadedLatencySamples: [LatencySample]
    var downloadReliability: ReliabilityAssessment
    var uploadReliability: ReliabilityAssessment
}

struct NetworkEvent: Codable, Sendable {
    var elapsed: Double
    var kind: String
    var oldPath: String?
    var newPath: String?
}

struct SessionResult: Codable, Identifiable, Sendable {
    var id: UUID = UUID()
    var startedAt: Date
    var mode: TestMode
    var status: MeasurementStage
    var isSimulated: Bool
    var configuration: TestPolicy
    var estimate: Estimate
    var actualDuration: Double
    var actualBytes: Int64
    var context: NetworkSnapshot
    var selectedServer: ServerDescriptor?
    var serverDiscovery: [ServerProbeResult] = []
    var serverComparisons: [ServerComparison] = []
    var latencySamples: [LatencySample]
    var downloadLoadedLatencySamples: [LatencySample] = []
    var uploadLoadedLatencySamples: [LatencySample] = []
    var downloadSamples: [ThroughputSample]
    var uploadSamples: [ThroughputSample]
    var downloadStatistics: ThroughputStatistics?
    var uploadStatistics: ThroughputStatistics?
    var networkEvents: [NetworkEvent]
    var httpMetrics: [HTTPTransactionMetric] = []
    var downloadReliability: ReliabilityAssessment?
    var uploadReliability: ReliabilityAssessment?

    enum CodingKeys: String, CodingKey {
        case id, startedAt, mode, status, isSimulated, configuration, estimate, actualDuration, actualBytes
        case context, selectedServer, serverDiscovery, serverComparisons, latencySamples, downloadLoadedLatencySamples, uploadLoadedLatencySamples
        case downloadSamples, uploadSamples, downloadStatistics, uploadStatistics
        case networkEvents, httpMetrics, downloadReliability, uploadReliability
    }

    init(id: UUID = UUID(), startedAt: Date, mode: TestMode, status: MeasurementStage, isSimulated: Bool,
         configuration: TestPolicy, estimate: Estimate, actualDuration: Double, actualBytes: Int64,
         context: NetworkSnapshot, selectedServer: ServerDescriptor?, serverDiscovery: [ServerProbeResult] = [],
         serverComparisons: [ServerComparison] = [],
         latencySamples: [LatencySample],
         downloadLoadedLatencySamples: [LatencySample] = [], uploadLoadedLatencySamples: [LatencySample] = [],
         downloadSamples: [ThroughputSample], uploadSamples: [ThroughputSample],
         downloadStatistics: ThroughputStatistics? = nil, uploadStatistics: ThroughputStatistics? = nil,
         networkEvents: [NetworkEvent],
         httpMetrics: [HTTPTransactionMetric] = [], downloadReliability: ReliabilityAssessment?,
         uploadReliability: ReliabilityAssessment?) {
        self.id = id; self.startedAt = startedAt; self.mode = mode; self.status = status
        self.isSimulated = isSimulated; self.configuration = configuration; self.estimate = estimate
        self.actualDuration = actualDuration; self.actualBytes = actualBytes; self.context = context
        self.selectedServer = selectedServer; self.serverDiscovery = serverDiscovery
        self.serverComparisons = serverComparisons
        self.latencySamples = latencySamples
        self.downloadLoadedLatencySamples = downloadLoadedLatencySamples
        self.uploadLoadedLatencySamples = uploadLoadedLatencySamples
        self.downloadSamples = downloadSamples; self.uploadSamples = uploadSamples
        self.downloadStatistics = downloadStatistics; self.uploadStatistics = uploadStatistics
        self.networkEvents = networkEvents; self.httpMetrics = httpMetrics
        self.downloadReliability = downloadReliability; self.uploadReliability = uploadReliability
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        mode = try values.decode(TestMode.self, forKey: .mode)
        status = try values.decode(MeasurementStage.self, forKey: .status)
        isSimulated = try values.decode(Bool.self, forKey: .isSimulated)
        configuration = try values.decode(TestPolicy.self, forKey: .configuration)
        estimate = try values.decode(Estimate.self, forKey: .estimate)
        actualDuration = try values.decode(Double.self, forKey: .actualDuration)
        actualBytes = try values.decode(Int64.self, forKey: .actualBytes)
        context = try values.decode(NetworkSnapshot.self, forKey: .context)
        selectedServer = try values.decodeIfPresent(ServerDescriptor.self, forKey: .selectedServer)
        serverDiscovery = try values.decodeIfPresent([ServerProbeResult].self, forKey: .serverDiscovery) ?? []
        serverComparisons = try values.decodeIfPresent([ServerComparison].self, forKey: .serverComparisons) ?? []
        latencySamples = try values.decode([LatencySample].self, forKey: .latencySamples)
        downloadLoadedLatencySamples = try values.decodeIfPresent([LatencySample].self, forKey: .downloadLoadedLatencySamples) ?? []
        uploadLoadedLatencySamples = try values.decodeIfPresent([LatencySample].self, forKey: .uploadLoadedLatencySamples) ?? []
        downloadSamples = try values.decode([ThroughputSample].self, forKey: .downloadSamples)
        uploadSamples = try values.decode([ThroughputSample].self, forKey: .uploadSamples)
        downloadStatistics = try values.decodeIfPresent(ThroughputStatistics.self, forKey: .downloadStatistics)
        uploadStatistics = try values.decodeIfPresent(ThroughputStatistics.self, forKey: .uploadStatistics)
        networkEvents = try values.decodeIfPresent([NetworkEvent].self, forKey: .networkEvents) ?? []
        httpMetrics = try values.decodeIfPresent([HTTPTransactionMetric].self, forKey: .httpMetrics) ?? []
        downloadReliability = try values.decodeIfPresent(ReliabilityAssessment.self, forKey: .downloadReliability)
        uploadReliability = try values.decodeIfPresent(ReliabilityAssessment.self, forKey: .uploadReliability)
    }
}

enum MeasurementEvent: Sendable {
    case stage(MeasurementStage)
    case server(ServerDescriptor)
    case networkContext(NetworkSnapshot)
    case networkChange(NetworkEvent)
    case latency(LatencySample)
    case loadedLatency(MeasurementStage, LatencySample)
    case throughput(MeasurementStage, ThroughputSample, ReliabilityAssessment)
    case finished(SessionResult)
}
