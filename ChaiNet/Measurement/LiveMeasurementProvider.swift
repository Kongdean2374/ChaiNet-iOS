import Foundation
import Network

/// HTTP request failure is recorded as request loss; it is not ICMP packet loss.
@MainActor
final class LiveMeasurementProvider: MeasurementProviding {
    private let manifestURL: URL?
    init(manifestURL: URL? = nil) { self.manifestURL = manifestURL }
    private var session: URLSession?
    private var tasks: [URLSessionTask] = []
    private var completedBytes: Int64 = 0
    private var failures = 0
    private var accepting = false
    private var measurementGeneration = 0
    private var loadedDown: [LatencySample] = []
    private var loadedUp: [LatencySample] = []
    private var pathMonitor: NWPathMonitor?
    private var lastPath: String?
    private var networkEvents: [NetworkEvent] = []

    func run(mode: TestMode, policy: TestPolicy, estimate: Estimate,
             onEvent: @escaping @MainActor (MeasurementEvent) -> Void) async throws -> SessionResult {
        let start = Date()
        networkEvents = []
        lastPath = nil
        loadedDown = []
        loadedUp = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let metricsCollector = HTTPMetricsCollector()
        let session = URLSession(configuration: configuration, delegate: metricsCollector, delegateQueue: nil)
        self.session = session
        observePath(since: start, onEvent: onEvent)
        defer {
            pathMonitor?.cancel(); pathMonitor = nil
            accepting = false; tasks.forEach { $0.cancel() }; session.invalidateAndCancel(); self.session = nil; tasks = []
        }
        onEvent(.stage(.discovery))
        let probes = await ServerDiscoveryEngine(manifestURL: manifestURL).discover(using: session)
        let servers = probes.filter { $0.successful > 0 }.map(\.server)
        guard let server = servers.first else { throw MeasurementError.noServer }
        if mode == .multiServer && servers.count < 2 { throw MeasurementError.multiServerUnavailable }
        let context = await NetworkContextEngine().snapshot()
        onEvent(.networkContext(context))
        guard context.interface != nil else { throw MeasurementError.offline }
        onEvent(.server(server))
        onEvent(.stage(.latency))
        var latencies: [LatencySample] = []
        for index in 0..<(mode == .quick ? 12 : 30) {
            try Task.checkCancellation()
            let begin = Date()
            do {
                var request = URLRequest(url: Self.uncached(server.pingEndpoint!))
                request.cachePolicy = .reloadIgnoringLocalCacheData
                let (_, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MeasurementError.invalidResponse }
                let sample = LatencySample(elapsed: Date().timeIntervalSince(start), milliseconds: Date().timeIntervalSince(begin) * 1000)
                latencies.append(sample)
                onEvent(.latency(sample))
            } catch {
                let sample = LatencySample(elapsed: Date().timeIntervalSince(start), milliseconds: nil)
                latencies.append(sample)
                onEvent(.latency(sample))
            }
            if index < 29 { try await Task.sleep(for: .milliseconds(80)) }
        }
        let down = try await measure(.download, server: server, policy: policy, start: start, onEvent: onEvent)
        let downReliability = ReliabilityEngine.assess(down, policy: policy,
                                                       pathChanged: !networkEvents.isEmpty, connectionFailures: failures)
        let up = try await measure(.upload, server: server, policy: policy, start: start, onEvent: onEvent)
        let upReliability = ReliabilityEngine.assess(up, policy: policy,
                                                     pathChanged: !networkEvents.isEmpty, connectionFailures: failures)
        let selectedLoadedDown = loadedDown
        let selectedLoadedUp = loadedUp
        var comparisons: [ServerComparison] = []
        if mode == .multiServer, let alternate = servers.dropFirst().first {
            loadedDown = []
            loadedUp = []
            onEvent(.server(alternate))
            let alternateDown = try await measure(.download, server: alternate, policy: policy, start: start, onEvent: onEvent)
            let alternateDownReliability = ReliabilityEngine.assess(alternateDown, policy: policy,
                                                                    pathChanged: !networkEvents.isEmpty, connectionFailures: failures)
            let alternateUp = try await measure(.upload, server: alternate, policy: policy, start: start, onEvent: onEvent)
            let alternateUpReliability = ReliabilityEngine.assess(alternateUp, policy: policy,
                                                                  pathChanged: !networkEvents.isEmpty, connectionFailures: failures)
            comparisons.append(ServerComparison(server: alternate, downloadSamples: alternateDown,
                                                uploadSamples: alternateUp,
                                                downloadStatistics: StatisticsEngine.throughput(alternateDown),
                                                uploadStatistics: StatisticsEngine.throughput(alternateUp),
                                                downloadLoadedLatencySamples: loadedDown,
                                                uploadLoadedLatencySamples: loadedUp,
                                                downloadReliability: alternateDownReliability,
                                                uploadReliability: alternateUpReliability))
            loadedDown = selectedLoadedDown
            loadedUp = selectedLoadedUp
        }
        onEvent(.stage(.analysis))
        let bytes = down.reduce(Int64(0)) { $0 + $1.bytes } + up.reduce(Int64(0)) { $0 + $1.bytes } +
            comparisons.reduce(Int64(0)) { total, comparison in
                total + comparison.downloadSamples.reduce(Int64(0)) { $0 + $1.bytes } +
                    comparison.uploadSamples.reduce(Int64(0)) { $0 + $1.bytes }
            }
        let httpMetrics = await metricsCollector.store.snapshot()
        let result = SessionResult(startedAt: start, mode: mode, status: .completed, isSimulated: false,
                                   configuration: policy, estimate: estimate, actualDuration: Date().timeIntervalSince(start),
                                   actualBytes: bytes, context: context, selectedServer: server,
                                   serverDiscovery: probes, serverComparisons: comparisons,
                                   latencySamples: latencies, downloadLoadedLatencySamples: selectedLoadedDown,
                                   uploadLoadedLatencySamples: selectedLoadedUp, downloadSamples: down, uploadSamples: up,
                                   downloadStatistics: StatisticsEngine.throughput(down),
                                   uploadStatistics: StatisticsEngine.throughput(up),
                                   networkEvents: networkEvents, httpMetrics: httpMetrics,
                                   downloadReliability: downReliability, uploadReliability: upReliability)
        onEvent(.finished(result))
        return result
    }

    private func measure(_ direction: MeasurementStage, server: ServerDescriptor, policy: TestPolicy, start: Date,
                         onEvent: @escaping @MainActor (MeasurementEvent) -> Void) async throws -> [ThroughputSample] {
        guard let session else { throw MeasurementError.noServer }
        onEvent(.stage(direction))
        accepting = true
        measurementGeneration += 1
        let generation = measurementGeneration
        completedBytes = 0
        failures = 0
        tasks = []
        var samples: [ThroughputSample] = []
        var target = policy.targetDuration
        var streams = policy.minStreams
        let launch: () -> Void = { [weak self] in
            guard let self, self.accepting else { return }
            let url: URL
            if direction == .download {
                guard let base = server.downloadEndpoint, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
                components.queryItems = (components.queryItems ?? []).filter { $0.name != "bytes" && $0.name != "t" } +
                    [URLQueryItem(name: "bytes", value: "8388608"), URLQueryItem(name: "t", value: UUID().uuidString)]
                guard let formed = components.url else { return }
                url = formed
            } else { guard let formed = server.uploadEndpoint else { return }; url = formed }
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if direction == .upload { request.httpMethod = "POST" }
            let task: URLSessionTask
            if direction == .upload {
                let payload = Data(repeating: 0xA5, count: 8 * 1024 * 1024)
                task = session.uploadTask(with: request, from: payload) { [weak self] _, response, error in
                    Task { @MainActor in self?.complete(generation: generation, response: response, error: error) }
                }
            } else {
                task = session.dataTask(with: request) { [weak self] _, response, error in
                    Task { @MainActor in self?.complete(generation: generation, response: response, error: error) }
                }
            }
            self.tasks.append(task)
            task.resume()
        }
        for _ in 0..<streams { launch() }
        var previousBytes: Int64 = 0
        var elapsed = 0.0
        let directionStart = Date()
        var previousSampleTime = directionStart
        var previousRampMean = 0.0
        var nextRampAt = 1.6
        var latencyProbes: [Task<Void, Never>] = []
        defer { latencyProbes.forEach { $0.cancel() } }
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(200))
            let sampleTime = Date()
            let sampleDuration = max(0.001, sampleTime.timeIntervalSince(previousSampleTime))
            previousSampleTime = sampleTime
            elapsed = sampleTime.timeIntervalSince(directionStart)
            // URLSessionTask's counters are read while tasks are active; completed bytes remain in completedBytes.
            let current = completedBytes + tasks.reduce(Int64(0)) { subtotal, task in
                subtotal + (direction == .download ? task.countOfBytesReceived : task.countOfBytesSent)
            }
            let delta = max(0, current - previousBytes)
            previousBytes = current
            let completed = tasks.filter { $0.state == .completed }
            completedBytes += completed.reduce(Int64(0)) { subtotal, task in
                subtotal + (direction == .download ? task.countOfBytesReceived : task.countOfBytesSent)
            }
            tasks.removeAll { $0.state == .completed }
            let sample = ThroughputSample(elapsed: sampleTime.timeIntervalSince(start),
                                          mbps: Double(delta) * 8 / sampleDuration / 1_000_000,
                                          bytes: delta, activeStreams: tasks.filter { $0.state == .running }.count,
                                          intervalSeconds: sampleDuration)
            samples.append(sample)
            let assessment = ReliabilityEngine.assess(samples, policy: policy, rampUpComplete: elapsed >= 3,
                                                       pathChanged: !networkEvents.isEmpty, connectionFailures: failures)
            onEvent(.throughput(direction, sample, assessment))
            if samples.count.isMultiple(of: 2), let ping = server.pingEndpoint {
                let probe = Task { @MainActor [weak self] in
                    let begin = Date()
                    var request = URLRequest(url: Self.uncached(ping))
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    let measured: Double?
                    do {
                        let (_, response) = try await session.data(for: request)
                        measured = (response as? HTTPURLResponse)?.statusCode == 200 ? Date().timeIntervalSince(begin) * 1000 : nil
                    } catch { measured = nil }
                    guard !Task.isCancelled, let self else { return }
                    let value = LatencySample(elapsed: Date().timeIntervalSince(start), milliseconds: measured)
                    if direction == .download { self.loadedDown.append(value) }
                    else { self.loadedUp.append(value) }
                    onEvent(.loadedLatency(direction, value))
                }
                latencyProbes.append(probe)
            }
            if elapsed >= nextRampAt && streams < policy.maxStreams {
                nextRampAt += 1.6
                let recent = StatisticsEngine.mean(samples.suffix(8).map(\.mbps))
                if previousRampMean == 0 || recent > previousRampMean * (1 + policy.throughputGainThreshold) {
                    previousRampMean = recent
                    let count = min(streams, policy.maxStreams - streams)
                    streams += count
                    for _ in 0..<count { launch() }
                }
            }
            // Replace completed requests so the stream stays saturated.
            let active = tasks.filter { $0.state == .running }.count
            for _ in active..<streams { launch() }
            switch AdaptiveDurationEngine.decide(elapsed: elapsed, currentTarget: target, policy: policy,
                                                 assessment: assessment, rampUpComplete: elapsed >= 3) {
            case .finish, .maximumReached: accepting = false; tasks.forEach { $0.cancel() }; tasks = []; return samples
            case .continueUntil(let next): target = next
            }
        }
    }

    private func complete(generation: Int, response: URLResponse?, error: Error?) {
        guard accepting, measurementGeneration == generation else { return }
        if error != nil || (response as? HTTPURLResponse)?.statusCode != 200 { failures += 1 }
        // Retain the counters before removing finished tasks from the current sample window.
        // Completed tasks stay in `tasks` until the stage ends, so their byte count is included.
    }

    private static func uncached(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "t", value: UUID().uuidString)]
        return components.url ?? url
    }

    private func observePath(since start: Date, onEvent: @escaping @MainActor (MeasurementEvent) -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let name = path.status != .satisfied ? "Offline" :
                path.usesInterfaceType(.wifi) ? "Wi-Fi" :
                path.usesInterfaceType(.cellular) ? "Cellular" :
                path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : "Other"
            Task { @MainActor [weak self] in
                guard let self, self.pathMonitor != nil else { return }
                if let old = self.lastPath, old != name {
                    let event = NetworkEvent(elapsed: Date().timeIntervalSince(start), kind: "pathChange",
                                             oldPath: old, newPath: name)
                    self.networkEvents.append(event)
                    onEvent(.networkChange(event))
                }
                self.lastPath = name
            }
        }
        monitor.start(queue: DispatchQueue(label: "cc.chaihome.path-events"))
        pathMonitor = monitor
    }
}

enum MeasurementError: LocalizedError {
    case offline, noServer, invalidResponse, multiServerUnavailable
    var errorDescription: String? {
        switch self {
        case .offline: "目前沒有可用的網路連線"
        case .noServer: "找不到可用測速伺服器"
        case .invalidResponse: "伺服器傳回非預期結果"
        case .multiServerUnavailable: "目前只有一個已驗證的測速節點，無法進行多伺服器比較"
        }
    }
}

struct NetworkContextEngine {
    func snapshot() async -> NetworkSnapshot {
        let monitor = NWPathMonitor()
        let path: NWPath = await withCheckedContinuation { continuation in
            monitor.pathUpdateHandler = { path in monitor.cancel(); continuation.resume(returning: path) }
            monitor.start(queue: DispatchQueue(label: "cc.chaihome.path"))
        }
        let interface: String? = path.status != .satisfied ? nil : path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.cellular) ? "Cellular" : path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : "Other"
        var publicIP: String?
        if let url = URL(string: "https://speed.cloudflare.com/cdn-cgi/trace"),
           let result = try? await URLSession.shared.data(from: url),
           (result.1 as? HTTPURLResponse)?.statusCode == 200,
           result.0.count < 4_096,
           let body = String(data: result.0, encoding: .utf8) {
            publicIP = body.split(separator: "\n").first { $0.hasPrefix("ip=") }.map { String($0.dropFirst(3)) }
        }
        return NetworkSnapshot(capturedAt: Date(), interface: interface, expensive: path.isExpensive,
                               constrained: path.isConstrained,
                               publicIPv4: publicIP?.contains(".") == true ? publicIP : nil,
                               publicIPv6: publicIP?.contains(":") == true ? publicIP : nil,
                               ssid: nil,
                               note: "Public IP 由 Cloudflare trace 觀察；SSID/BSSID 沒有權限時 unavailable")
    }
}
