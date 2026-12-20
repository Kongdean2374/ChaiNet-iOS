import Foundation

/// 量測引擎：一次按壓自動跑完
/// 環境記錄 → 閒置延遲 10s → 單流下載 10s → 單流上傳 10s → 下載飽和 60s → 上傳飽和 60s → 彙總報告。
/// 負載延遲由獨立探針在下載/上傳飽和期間同步量測（非事後補測），依階段分桶。
/// 全程零可調參數。
///
/// v2 即時顯示架構：
/// - 引擎的位元組計數在 URLSession delegate 回調中只做 thread-safe 累加（ByteCounter），不 publish 狀態。
/// - UI 狀態由獨立的 100ms 輪詢迴圈讀取計數器：速率以最近 1 秒滑動視窗換算，數字以 10Hz 平滑更新。
/// - 即時圖表只吃降採樣後的點（上限約 200 點，舊資料成對聚合），渲染成本與測速時長無關。
/// - 時間序列取樣（250ms）與 UI 輪詢分離：前者只負責把原始數據寫入報告，不驅動畫面數字。
@MainActor
final class MeasurementEngine: ObservableObject {
    @Published var isRunning = false
    @Published var currentPhase: TestPhase?
    /// 目前階段總秒數（即時圖表固定 x 軸範圍用）
    @Published var phaseDurationSeconds: Double = 0
    @Published var phaseProgress: Double = 0
    @Published var phaseRemainingSeconds: Double = 0
    @Published var currentDownloadMbps: Double = 0
    @Published var currentUploadMbps: Double = 0
    @Published var currentLatencyMs: Double?
    @Published var totalBytes: Int64 = 0
    /// 即時折線圖資料（已降採樣，僅目前階段）
    @Published var liveChartPoints: [LiveChartPoint] = []
    @Published var liveSamples: [Sample] = []
    @Published var report: TestReport?

    /// 規格固定參數（不可由使用者調整）
    private enum Spec {
        static let idleSeconds: Double = 10
        static let singleSeconds: Double = 10
        static let downloadSeconds: Double = 60
        static let uploadSeconds: Double = 60
        static let connections = 12
        /// 時間序列取樣間隔（寫入報告／CSV 的原始數據）
        static let sampleIntervalNs: UInt64 = 250_000_000
        /// UI 輪詢間隔（即時數字與圖表更新頻率，10Hz）
        static let uiPollIntervalNs: UInt64 = 100_000_000
        static let probeIntervalNs: UInt64 = 150_000_000
        /// 飽和階段的 ramp-up（統計排除、圖表標記）
        static let rampUpSeconds: Double = 3
        /// 單流階段的 ramp-up（連線建立期，統計排除）
        static let singleRampUpSeconds: Double = 1
        /// 即時圖表點數上限（超過時成對聚合降採樣）
        static let chartMaxPoints = 200
    }

    private let pathMonitor = ConnectionTypeMonitor()
    private var runTask: Task<Void, Never>?
    private var testStartDate = Date()
    private var phaseStartElapsed: Double = 0
    private var phaseDuration: Double = 0
    private var thermalMaxState: ProcessInfo.ThermalState = .nominal
    private var activeCore: NetworkCore?
    /// 即時圖表的降採樣緩衝（僅主執行緒存取）
    private var chartBuffer: [LiveChartPoint] = []

    func start() {
        guard !isRunning else { return }
        report = nil
        liveSamples = []
        liveChartPoints = []
        chartBuffer = []
        currentDownloadMbps = 0
        currentUploadMbps = 0
        currentLatencyMs = nil
        totalBytes = 0
        phaseProgress = 0
        phaseRemainingSeconds = 0
        phaseDurationSeconds = 0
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
        liveChartPoints = []
        chartBuffer = []
        currentPhase = nil
    }

    // MARK: - 主流程

    private func run() async {
        let core = NetworkCore()
        activeCore = core
        pathMonitor.start()
        testStartDate = Date()
        let thermalStart = ProcessInfo.processInfo.thermalState
        thermalMaxState = thermalStart

        // 階段 0：伺服器資訊（Anycast 落點）
        let meta = await CloudflareAPI.fetchMeta()

        // 探針（獨立連線，貫穿全程，依階段分桶；metrics 另由 ProbeMetricsDelegate 收集）
        let probeMetricsDelegate = ProbeMetricsDelegate(store: core.metrics)
        let probeTask = Task.detached {
            while !Task.isCancelled {
                let start = Date()
                do {
                    var request = URLRequest(url: Cloudflare.pingURL)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    _ = try await core.probeSession.data(for: request, delegate: probeMetricsDelegate)
                    core.tracker.recordSuccess(rtt: Date().timeIntervalSince(start) * 1000)
                } catch {
                    if !Task.isCancelled { core.tracker.recordFailure() }
                }
                try? await Task.sleep(nanoseconds: Spec.probeIntervalNs)
            }
        }

        // 取樣器（250ms 一筆時間序列，僅寫入報告數據）與 UI 輪詢（100ms，驅動即時畫面）
        let samplerTask = Task { await self.samplingLoop(core: core) }
        let pollTask = Task { await self.uiPollLoop(core: core) }

        var completed = true
        var idleTiming: TaskTiming?
        var singleDownloadTiming: TaskTiming?
        var singleUploadTiming: TaskTiming?

        // 階段 1：閒置延遲
        await runPhase(.idle, seconds: Spec.idleSeconds)
        idleTiming = core.metrics.drain("probe")
        if Task.isCancelled { completed = false }

        // 階段 2：單流下載（1 條連線）
        if completed {
            core.startDownloads(connections: 1, tag: "single-download")
            await runPhase(.singleDownload, seconds: Spec.singleSeconds)
            core.stopDownloads()
            singleDownloadTiming = core.metrics.drain("single-download")
            if Task.isCancelled { completed = false }
        }

        // 階段 3：單流上傳（1 條連線）
        if completed {
            core.startUploads(connections: 1, tag: "single-upload")
            await runPhase(.singleUpload, seconds: Spec.singleSeconds)
            core.stopUploads()
            singleUploadTiming = core.metrics.drain("single-upload")
            if Task.isCancelled { completed = false }
        }

        // 階段 4：下載飽和
        if completed {
            core.startDownloads(connections: Spec.connections)
            await runPhase(.download, seconds: Spec.downloadSeconds)
            core.stopDownloads()
            if Task.isCancelled { completed = false }
        }

        // 階段 5：上傳飽和
        if completed {
            core.startUploads(connections: Spec.connections)
            await runPhase(.upload, seconds: Spec.uploadSeconds)
            core.stopUploads()
            if Task.isCancelled { completed = false }
        }

        // 彙總：停止探針、取樣與輪詢
        core.stopAll()
        probeTask.cancel()
        samplerTask.cancel()
        pollTask.cancel()

        let thermalEnd = ProcessInfo.processInfo.thermalState
        if thermalEnd.severity > thermalMaxState.severity { thermalMaxState = thermalEnd }

        let timings = PhaseTimings(
            idle: idleTiming,
            singleDownload: singleDownloadTiming,
            singleUpload: singleUploadTiming
        )

        let rep = buildReport(
            core: core,
            startDate: testStartDate,
            completed: completed,
            thermalStart: thermalStart,
            thermalEnd: thermalEnd,
            meta: meta,
            timings: timings
        )
        HistoryStore.save(rep)
        report = rep
        currentPhase = nil
        activeCore = nil
        isRunning = false
    }

    private func runPhase(_ phase: TestPhase, seconds: Double) async {
        currentPhase = phase
        phaseDurationSeconds = seconds
        phaseStartElapsed = Date().timeIntervalSince(testStartDate)
        phaseDuration = seconds
        phaseProgress = 0
        phaseRemainingSeconds = seconds
        // 探針分桶必須跟著階段切換（v1 未接線，導致負載延遲全數誤入閒置桶）
        activeCore?.tracker.setPhase(phase)
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: - UI 輪詢（100ms）：即時數字、滑動視窗速率、圖表降採樣

    private func uiPollLoop(core: NetworkCore) async {
        var window: [(time: Date, down: Int64, up: Int64)] = []
        var lastChartPhase: TestPhase?
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: Spec.uiPollIntervalNs)
            if Task.isCancelled { break }
            let now = Date()
            let (down, up) = core.counter.totals()
            totalBytes = down + up
            currentLatencyMs = core.tracker.latestRtt()

            // 階段切換時重置視窗與圖表，避免跨階段混算
            let phase = currentPhase
            if phase != lastChartPhase {
                window.removeAll()
                chartBuffer = []
                liveChartPoints = []
                lastChartPhase = phase
            }

            // 滑動視窗：以約 1 秒前的計數器快照換算速率
            window.append((time: now, down: down, up: up))
            let cutoff = now.addingTimeInterval(-1.0)
            while window.count > 2 && window[1].time <= cutoff { window.removeFirst() }
            if let ref = window.first {
                let dt = now.timeIntervalSince(ref.time)
                if dt >= 0.3 {
                    currentDownloadMbps = Double(down - ref.down) * 8.0 / dt / 1_000_000.0
                    currentUploadMbps = Double(up - ref.up) * 8.0 / dt / 1_000_000.0
                }
            }

            // 階段進度
            let elapsed = now.timeIntervalSince(testStartDate)
            if phaseDuration > 0 {
                let phaseElapsed = elapsed - phaseStartElapsed
                phaseProgress = min(1, max(0, phaseElapsed / phaseDuration))
                phaseRemainingSeconds = max(0, phaseDuration - phaseElapsed)
            }

            // 圖表：每 100ms 餵一點，超過上限即成對聚合（渲染成本與時長無關）
            if let phase {
                let x = max(0, elapsed - phaseStartElapsed)
                let y: Double
                switch phase {
                case .idle: y = core.tracker.latestRtt() ?? 0
                case .download, .singleDownload: y = currentDownloadMbps
                case .upload, .singleUpload: y = currentUploadMbps
                }
                appendChartPoint(x: x, y: y)
            }
        }
    }

    private func appendChartPoint(x: Double, y: Double) {
        chartBuffer.append(LiveChartPoint(elapsed: x, rate: y))
        if chartBuffer.count > Spec.chartMaxPoints * 11 / 10 {
            var merged: [LiveChartPoint] = []
            merged.reserveCapacity(chartBuffer.count / 2 + 1)
            var i = 0
            while i < chartBuffer.count {
                if i + 1 < chartBuffer.count {
                    let a = chartBuffer[i]
                    let b = chartBuffer[i + 1]
                    merged.append(LiveChartPoint(
                        elapsed: (a.elapsed + b.elapsed) / 2,
                        rate: (a.rate + b.rate) / 2
                    ))
                    i += 2
                } else {
                    merged.append(chartBuffer[i])
                    i += 1
                }
            }
            chartBuffer = merged
        }
        liveChartPoints = chartBuffer
    }

    // MARK: - 時間序列取樣（250ms，僅供報告／匯出）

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
            let rampSeconds: Double
            switch phase {
            case .download, .upload: rampSeconds = Spec.rampUpSeconds
            case .singleDownload, .singleUpload: rampSeconds = Spec.singleRampUpSeconds
            case .idle: rampSeconds = 0
            }
            let isRampUp = phase != .idle && (elapsed - phaseStartElapsed < rampSeconds)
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
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal.severity > thermalMaxState.severity { thermalMaxState = thermal }
        }
    }

    // MARK: - 報告彙總

    private func buildReport(core: NetworkCore, startDate: Date, completed: Bool,
                             thermalStart: ProcessInfo.ThermalState,
                             thermalEnd: ProcessInfo.ThermalState,
                             meta: CFMeta?,
                             timings: PhaseTimings) -> TestReport {
        let samples = liveSamples
        let downStable = samples.filter { $0.phase == .download && !$0.isRampUp }.map(\.downloadMbps)
        let upStable = samples.filter { $0.phase == .upload && !$0.isRampUp }.map(\.uploadMbps)
        let downStats = Stats.from(downStable)
        let upStats = Stats.from(upStable)
        let singleDownStats = Stats.from(
            samples.filter { $0.phase == .singleDownload && !$0.isRampUp }.map(\.downloadMbps)
        )
        let singleUpStats = Stats.from(
            samples.filter { $0.phase == .singleUpload && !$0.isRampUp }.map(\.uploadMbps)
        )

        let snap = core.tracker.snapshot()
        let idleStats = Stats.from(snap.idle)
        let loadedDownStats = Stats.from(snap.download)
        let loadedUpStats = Stats.from(snap.upload)
        let loadedJitter = ProbeTracker.jitter(of: snap.download + snap.upload)
        let idleJitter = ProbeTracker.jitter(of: snap.idle)
        let loadedDownJitter = ProbeTracker.jitter(of: snap.download)
        let loadedUpJitter = ProbeTracker.jitter(of: snap.upload)

        // 丟包：Cloudflare 端點不提供 UDP 探針，本版以 TCP 探針失敗率估算，明確標示為估算值。
        // v2 起依階段分開：下載負載／上傳負載各一組，合併值維持 v1 定義。
        func lossPercent(attempts: Int, failures: Int) -> Double {
            attempts > 0 ? Double(failures) / Double(attempts) * 100.0 : 0
        }
        let lossCombined = lossPercent(attempts: snap.loadedAttempts, failures: snap.loadedFailures)
        let lossDownload = lossPercent(attempts: snap.downloadAttempts, failures: snap.downloadFailures)
        let lossUpload = lossPercent(attempts: snap.uploadAttempts, failures: snap.uploadFailures)
        let lossMethod = "估算值：以負載期間 TCP 探針（__ping）失敗次數／總次數推估，非 UDP 實測"

        let totals = core.counter.totals()
        let total = totals.down + totals.up

        let negotiatedProtocol = timings.singleDownload?.negotiatedProtocol
            ?? timings.singleUpload?.negotiatedProtocol
            ?? timings.idle?.negotiatedProtocol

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
            serverCountry: meta?.country,
            negotiatedProtocol: negotiatedProtocol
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
            packetLossPercent: lossCombined,
            packetLossMethod: lossMethod,
            totalBytes: total,
            durationSeconds: Date().timeIntervalSince(startDate),
            downloadSaturated: isSaturated(stats: downStats, stableSampleCount: downStable.count),
            uploadSaturated: isSaturated(stats: upStats, stableSampleCount: upStable.count),
            thermalWarning: thermalMaxState.severity >= ProcessInfo.ThermalState.serious.severity,
            samples: samples,
            singleDownload: singleDownStats,
            singleUpload: singleUpStats,
            loadedDownloadJitterMs: loadedDownJitter,
            loadedUploadJitterMs: loadedUpJitter,
            packetLossDownloadPercent: lossDownload,
            packetLossUploadPercent: lossUpload,
            timings: timings
        )
    }

    /// 飽和判定的啟發式：穩定段至少 30 秒（取樣 250ms → ≥120 筆），
    /// 且穩定段中位數達最大值 60% 以上（呈現持續高原，而非一路爬升或零星尖峰）。
    private func isSaturated(stats: Stats, stableSampleCount: Int) -> Bool {
        guard stableSampleCount >= 120, stats.max > 0 else { return false }
        return stats.median >= 0.6 * stats.max
    }
}
