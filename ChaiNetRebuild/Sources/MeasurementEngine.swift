import Foundation

/// 量測引擎：一次按壓自動跑完
/// 環境記錄 → 閒置延遲 10s → 下載飽和 60s → 上傳飽和 60s → 彙總報告。
/// 負載延遲由獨立探針在下載/上傳飽和期間同步量測（非事後補測）。
/// 全程零可調參數。
@MainActor
final class MeasurementEngine: ObservableObject {
    @Published var isRunning = false
    @Published var currentPhase: TestPhase?
    @Published var phaseProgress: Double = 0
    @Published var phaseRemainingSeconds: Double = 0
    @Published var currentDownloadMbps: Double = 0
    @Published var currentUploadMbps: Double = 0
    @Published var currentLatencyMs: Double?
    @Published var totalBytes: Int64 = 0
    @Published var liveSamples: [Sample] = []
    @Published var report: TestReport?

    /// 規格固定參數（不可由使用者調整）
    private enum Spec {
        static let idleSeconds: Double = 10
        static let downloadSeconds: Double = 60
        static let uploadSeconds: Double = 60
        static let connections = 12
        static let sampleIntervalNs: UInt64 = 250_000_000
        static let probeIntervalNs: UInt64 = 150_000_000
        static let rampUpSeconds: Double = 3
    }

    private let pathMonitor = ConnectionTypeMonitor()
    private var runTask: Task<Void, Never>?
    private var testStartDate = Date()
    private var phaseStartElapsed: Double = 0
    private var phaseDuration: Double = 0
    private var thermalMaxState: ProcessInfo.ThermalState = .nominal

    func start() {
        guard !isRunning else { return }
        report = nil
        liveSamples = []
        currentDownloadMbps = 0
        currentUploadMbps = 0
        currentLatencyMs = nil
        totalBytes = 0
        phaseProgress = 0
        phaseRemainingSeconds = 0
        isRunning = true
        runTask = Task { await self.run() }
    }

    func cancel() {
        runTask?.cancel()
    }

    /// 報告頁關閉後重置引擎狀態。
    func reset() {
        report = nil
        liveSamples = []
        currentPhase = nil
    }

    // MARK: - 主流程

    private func run() async {
        let core = NetworkCore()
        pathMonitor.start()
        testStartDate = Date()
        let thermalStart = ProcessInfo.processInfo.thermalState
        thermalMaxState = thermalStart

        // 階段 0：伺服器資訊（Anycast 落點）
        let meta = await CloudflareAPI.fetchMeta()

        // 探針（獨立連線，貫穿全程，依階段分桶）
        let probeTask = Task.detached {
            while !Task.isCancelled {
                let start = Date()
                do {
                    var request = URLRequest(url: Cloudflare.pingURL)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    _ = try await core.probeSession.data(for: request)
                    core.tracker.recordSuccess(rtt: Date().timeIntervalSince(start) * 1000)
                } catch {
                    if !Task.isCancelled { core.tracker.recordFailure() }
                }
                try? await Task.sleep(nanoseconds: Spec.probeIntervalNs)
            }
        }

        // 取樣器（250ms 一筆時間序列）
        let samplerTask = Task { await self.samplingLoop(core: core) }

        var completed = true

        // 階段 1：閒置延遲
        await runPhase(.idle, seconds: Spec.idleSeconds)
        if Task.isCancelled { completed = false }

        // 階段 2：下載飽和
        if completed {
            core.startDownloads(connections: Spec.connections)
            await runPhase(.download, seconds: Spec.downloadSeconds)
            core.stopDownloads()
            if Task.isCancelled { completed = false }
        }

        // 階段 3：上傳飽和
        if completed {
            core.startUploads(connections: Spec.connections)
            await runPhase(.upload, seconds: Spec.uploadSeconds)
            core.stopUploads()
            if Task.isCancelled { completed = false }
        }

        // 階段 4/5：停止探針與取樣 → 彙總
        core.stopAll()
        probeTask.cancel()
        samplerTask.cancel()

        let thermalEnd = ProcessInfo.processInfo.thermalState
        if thermalEnd.severity > thermalMaxState.severity { thermalMaxState = thermalEnd }

        let rep = buildReport(
            core: core,
            startDate: testStartDate,
            completed: completed,
            thermalStart: thermalStart,
            thermalEnd: thermalEnd,
            meta: meta
        )
        HistoryStore.save(rep)
        report = rep
        currentPhase = nil
        isRunning = false
    }

    private func runPhase(_ phase: TestPhase, seconds: Double) async {
        currentPhase = phase
        phaseStartElapsed = Date().timeIntervalSince(testStartDate)
        phaseDuration = seconds
        phaseProgress = 0
        phaseRemainingSeconds = seconds
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func samplingLoop(core: NetworkCore) async {
        var lastDown: Int64 = 0
        var lastUp: Int64 = 0
        var lastTime = Date()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Spec.sampleIntervalNs)
            if Task.isCancelled { break }
            let now = Date()
            let (down, up) = core.counter.totals()
            let dt = now.timeIntervalSince(lastTime)
            guard dt > 0 else { continue }
            let downRate = Double(down - lastDown) * 8.0 / dt / 1_000_000.0
            let upRate = Double(up - lastUp) * 8.0 / dt / 1_000_000.0
            lastDown = down
            lastUp = up
            lastTime = now

            let elapsed = now.timeIntervalSince(testStartDate)
            let phase = currentPhase ?? .idle
            let isRampUp = phase != .idle && (elapsed - phaseStartElapsed < Spec.rampUpSeconds)
            let sample = Sample(
                elapsed: elapsed,
                timestamp: now,
                phase: phase,
                downloadMbps: downRate,
                uploadMbps: upRate,
                latencyMs: core.tracker.latestRtt(),
                jitterMs: core.tracker.currentJitter(),
                bytesTransferred: down + up,
                isRampUp: isRampUp
            )
            liveSamples.append(sample)
            currentDownloadMbps = downRate
            currentUploadMbps = upRate
            currentLatencyMs = core.tracker.latestRtt()
            totalBytes = down + up
            if phaseDuration > 0 {
                let phaseElapsed = elapsed - phaseStartElapsed
                phaseProgress = min(1, max(0, phaseElapsed / phaseDuration))
                phaseRemainingSeconds = max(0, phaseDuration - phaseElapsed)
            }
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal.severity > thermalMaxState.severity { thermalMaxState = thermal }
        }
    }

    // MARK: - 報告彙總

    private func buildReport(core: NetworkCore, startDate: Date, completed: Bool,
                             thermalStart: ProcessInfo.ThermalState,
                             thermalEnd: ProcessInfo.ThermalState,
                             meta: CFMeta?) -> TestReport {
        let samples = liveSamples
        let downStable = samples.filter { $0.phase == .download && !$0.isRampUp }.map(\.downloadMbps)
        let upStable = samples.filter { $0.phase == .upload && !$0.isRampUp }.map(\.uploadMbps)
        let downStats = Stats.from(downStable)
        let upStats = Stats.from(upStable)

        let snap = core.tracker.snapshot()
        let idleStats = Stats.from(snap.idle)
        let loadedDownStats = Stats.from(snap.download)
        let loadedUpStats = Stats.from(snap.upload)
        let loadedJitter = ProbeTracker.jitter(of: snap.download + snap.upload)
        let idleJitter = ProbeTracker.jitter(of: snap.idle)

        // 丟包：Cloudflare 端點不提供 UDP 探針，本版以 TCP 探針失敗率估算，明確標示為估算值。
        let lossPercent = snap.loadedAttempts > 0
            ? Double(snap.loadedFailures) / Double(snap.loadedAttempts) * 100.0
            : 0
        let lossMethod = "估算值：以負載期間 TCP 探針（__ping）失敗次數／總次數推估，非 UDP 實測"

        let totals = core.counter.totals()
        let total = totals.down + totals.up

        let environment = EnvironmentInfo(
            deviceModel: EnvironmentCollector.deviceModel(),
            systemVersion: EnvironmentCollector.systemVersion(),
            carrierName: EnvironmentCollector.carrierName(),
            radioTechnology: EnvironmentCollector.radioTechnology(),
            connectionType: pathMonitor.snapshot(),
            batteryLevelPercent: EnvironmentCollector.batteryLevelPercent(),
            thermalStart: thermalStart.label,
            thermalEnd: thermalEnd.label,
            thermalMax: thermalMaxState.label,
            serverColo: meta?.colo,
            serverCity: meta?.city,
            serverCountry: meta?.country
        )

        return TestReport(
            id: UUID(),
            startTime: startDate,
            endTime: Date(),
            completed: completed,
            environment: environment,
            download: downStats,
            upload: upStats,
            idleLatency: idleStats,
            loadedDownloadLatency: loadedDownStats,
            loadedUploadLatency: loadedUpStats,
            idleJitterMs: idleJitter,
            loadedJitterMs: loadedJitter,
            packetLossPercent: lossPercent,
            packetLossMethod: lossMethod,
            totalBytes: total,
            durationSeconds: Date().timeIntervalSince(startDate),
            downloadSaturated: isSaturated(stats: downStats, stableSampleCount: downStable.count),
            uploadSaturated: isSaturated(stats: upStats, stableSampleCount: upStable.count),
            thermalWarning: thermalMaxState.severity >= ProcessInfo.ThermalState.serious.severity,
            samples: samples
        )
    }

    /// 飽和判定的啟發式：穩定段至少 30 秒（取樣 250ms → ≥120 筆），
    /// 且穩定段中位數達最大值 60% 以上（呈現持續高原，而非一路爬升或零星尖峰）。
    private func isSaturated(stats: Stats, stableSampleCount: Int) -> Bool {
        guard stableSampleCount >= 120, stats.max > 0 else { return false }
        return stats.median >= 0.6 * stats.max
    }
}
