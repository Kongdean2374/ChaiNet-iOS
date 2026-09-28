import Foundation
import SwiftData
import Observation

@MainActor
@Observable
final class MeasurementCoordinator {
    private(set) var stage: MeasurementStage = .idle
    private(set) var latencySamples: [LatencySample] = []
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

    func start(mode: TestMode, context: ModelContext, provider: any MeasurementProviding = LiveMeasurementProvider()) {
        guard task == nil else { return }
        stage = .idle
        result = nil
        errorMessage = nil
        latencySamples = []
        downloadSamples = []
        uploadSamples = []
        assessment = nil
        currentBytes = 0
        elapsed = 0
        startedAt = Date()
        let policy = TestPolicy.forMode(mode)
        let estimate = EstimateEngine.estimate(mode: mode, policy: policy)
        task = Task { @MainActor in
            do {
                let completed = try await provider.run(mode: mode, policy: policy, estimate: estimate) { [weak self] event in
                    self?.receive(event)
                }
                try context.insertAndSave(completed)
                result = completed
                stage = .completed
            } catch is CancellationError {
                stage = .cancelled
            } catch {
                errorMessage = error.localizedDescription
                stage = .failed
            }
            task = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        stage = .cancelled
    }

    private func receive(_ event: MeasurementEvent) {
        guard stage != .cancelled else { return }
        elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        switch event {
        case .stage(let value): stage = value
        case .latency(let value): latencySamples.append(value)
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
