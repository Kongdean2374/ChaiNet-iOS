import Foundation
import SwiftData
import Observation

@MainActor
@Observable
final class MeasurementCoordinator {
    private(set) var stage: MeasurementStage = .idle
    private(set) var latencySamples: [LatencySample] = []
    private(set) var downloadLoadedLatencySamples: [LatencySample] = []
    private(set) var uploadLoadedLatencySamples: [LatencySample] = []
    private(set) var networkEvents: [NetworkEvent] = []
    private(set) var currentServer: ServerDescriptor?
    private(set) var networkContext: NetworkSnapshot?
    private(set) var downloadSamples: [ThroughputSample] = []
    private(set) var uploadSamples: [ThroughputSample] = []
    private(set) var assessment: ReliabilityAssessment?
    private(set) var result: SessionResult?
    private(set) var errorMessage: String?
    private(set) var elapsed: Double = 0
    private(set) var currentBytes: Int64 = 0
    private var task: Task<Void, Never>?
    private var startedAt: Date?
    var isRunning: Bool { task != nil }

    func start(mode: TestMode, context: ModelContext, policy selectedPolicy: TestPolicy? = nil,
               preflightDownloadMbps: Double? = nil, provider: any MeasurementProviding) {
        guard task == nil else { return }
        stage = .idle
        result = nil
        errorMessage = nil
        latencySamples = []
        downloadLoadedLatencySamples = []
        uploadLoadedLatencySamples = []
        networkEvents = []
        currentServer = nil
        networkContext = nil
        downloadSamples = []
        uploadSamples = []
        assessment = nil
        currentBytes = 0
        elapsed = 0
        startedAt = Date()
        let policy = selectedPolicy ?? TestPolicy.forMode(mode)
        let estimate = EstimateEngine.estimate(mode: mode, policy: policy,
                                              preflightDownloadMbps: preflightDownloadMbps)
        task = Task { @MainActor in
            do {
                let completed = try await provider.run(mode: mode, policy: policy, estimate: estimate) { [weak self] event in
                    self?.receive(event)
                }
                try context.insertAndSave(completed)
                result = completed
                stage = .completed
            } catch {
                if Task.isCancelled || error is CancellationError {
                    let partial = partialResult(status: .cancelled, mode: mode, policy: policy, estimate: estimate,
                                                simulated: provider is MockMeasurementProvider)
                    do { try context.insertAndSave(partial); result = partial }
                    catch { errorMessage = "已取消，但儲存部分資料失敗：\(error.localizedDescription)" }
                    stage = .cancelled
                } else {
                    let failureDescription = error.localizedDescription
                    errorMessage = failureDescription
                    let partial = partialResult(status: .failed, mode: mode, policy: policy, estimate: estimate,
                                                simulated: provider is MockMeasurementProvider)
                    do { try context.insertAndSave(partial); result = partial }
                    catch { errorMessage = "\(failureDescription)；儲存部分資料失敗：\(error.localizedDescription)" }
                    stage = .failed
                }
            }
            task = nil
        }
    }

    func cancel() {
        task?.cancel()
        stage = .cancelled
    }

    private func partialResult(status: MeasurementStage, mode: TestMode, policy: TestPolicy,
                               estimate: Estimate, simulated: Bool) -> SessionResult {
        SessionResult(startedAt: startedAt ?? Date(), mode: mode, status: status,
                      isSimulated: simulated, configuration: policy,
                      estimate: estimate, actualDuration: max(elapsed, startedAt.map { Date().timeIntervalSince($0) } ?? 0),
                      actualBytes: currentBytes,
                      context: networkContext ?? NetworkSnapshot(capturedAt: startedAt ?? Date(), interface: nil,
                                                                 expensive: nil, constrained: nil, publicIPv4: nil,
                                                                 publicIPv6: nil, ssid: nil),
                      selectedServer: currentServer, latencySamples: latencySamples,
                      downloadLoadedLatencySamples: downloadLoadedLatencySamples,
                      uploadLoadedLatencySamples: uploadLoadedLatencySamples,
                      downloadSamples: downloadSamples, uploadSamples: uploadSamples,
                      downloadStatistics: StatisticsEngine.throughput(downloadSamples),
                      uploadStatistics: StatisticsEngine.throughput(uploadSamples),
                      networkEvents: networkEvents,
                      downloadReliability: nil, uploadReliability: nil)
    }

    private func receive(_ event: MeasurementEvent) {
        guard stage != .cancelled else { return }
        elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        switch event {
        case .stage(let value): stage = value
        case .server(let value):
            currentServer = value
            downloadSamples = []
            uploadSamples = []
            downloadLoadedLatencySamples = []
            uploadLoadedLatencySamples = []
        case .networkContext(let value): networkContext = value
        case .networkChange(let value): networkEvents.append(value)
        case .latency(let value): latencySamples.append(value)
        case .loadedLatency(let direction, let value):
            if direction == .download { downloadLoadedLatencySamples.append(value) }
            else if direction == .upload { uploadLoadedLatencySamples.append(value) }
        case .throughput(let direction, let value, let reliability):
            if direction == .download { downloadSamples.append(value) }
            else if direction == .upload { uploadSamples.append(value) }
            currentBytes += value.bytes
            assessment = reliability
        case .finished: break
        }
    }
}

private extension ModelContext {
    func insertAndSave(_ result: SessionResult) throws {
        insert(try SessionRecord(result: result))
        try save()
    }
}
