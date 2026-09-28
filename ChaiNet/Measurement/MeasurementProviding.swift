import Foundation

@MainActor
protocol MeasurementProviding {
    func run(mode: TestMode, policy: TestPolicy, estimate: Estimate,
             onEvent: @escaping @MainActor (MeasurementEvent) -> Void) async throws -> SessionResult
}

@MainActor
protocol SessionStoring {
    func save(_ result: SessionResult) throws
}
