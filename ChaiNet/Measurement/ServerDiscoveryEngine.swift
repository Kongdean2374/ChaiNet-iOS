import Foundation

struct ServerDiscoveryEngine {
    var manifestURL: URL?

    static let builtIn = ServerDescriptor(id: "cloudflare", name: "Cloudflare Edge", city: "自動路由",
                                          provider: "Cloudflare",
                                          downloadEndpoint: URL(string: "https://speed.cloudflare.com/__down"),
                                          uploadEndpoint: URL(string: "https://speed.cloudflare.com/__up"),
                                          pingEndpoint: URL(string: "https://speed.cloudflare.com/__down?bytes=0"))

    func candidates(using session: URLSession) async -> [ServerDescriptor] {
        var servers = [Self.builtIn]
        if let manifestURL, manifestURL.scheme == "https",
           let result = try? await session.data(from: manifestURL),
           (result.1 as? HTTPURLResponse)?.statusCode == 200,
           result.0.count < 1_000_000,
           let decoded = try? JSONDecoder().decode([ServerDescriptor].self, from: result.0) {
            servers.insert(contentsOf: decoded.filter(Self.isUsable), at: 0)
        }
        var ids = Set<String>()
        return servers.filter { ids.insert($0.id).inserted }
    }

    static func isUsable(_ server: ServerDescriptor) -> Bool {
        guard !server.id.isEmpty, let down = server.downloadEndpoint,
              let up = server.uploadEndpoint, let ping = server.pingEndpoint else { return false }
        return [down, up, ping].allSatisfy { $0.scheme == "https" && $0.host != nil }
    }

    func discover(using session: URLSession) async -> [ServerProbeResult] {
        let servers = await candidates(using: session)
        let results = await withTaskGroup(of: ServerProbeResult.self) { group in
            for server in servers.prefix(12) {
                group.addTask { await Self.probe(server, session: session) }
            }
            var found: [ServerProbeResult] = []
            for await result in group { found.append(result) }
            return found
        }
        return results.sorted { $0.score > $1.score }
    }

    private static func probe(_ server: ServerDescriptor, session: URLSession) async -> ServerProbeResult {
        guard let ping = server.pingEndpoint else {
            return ServerProbeResult(server: server, attempted: 3, successful: 0,
                                     medianRTTMilliseconds: nil, jitterMilliseconds: nil, score: 0)
        }
        var rtts: [Double] = []
        for _ in 0..<3 {
            guard var url = URLComponents(url: ping, resolvingAgainstBaseURL: false) else { continue }
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "t", value: UUID().uuidString)]
            guard let probeURL = url.url else { continue }
            let start = Date()
            if let result = try? await session.data(from: probeURL),
               (result.1 as? HTTPURLResponse)?.statusCode == 200 {
                rtts.append(Date().timeIntervalSince(start) * 1_000)
            }
        }
        let median = rtts.isEmpty ? nil : StatisticsEngine.median(rtts)
        let jitter = rtts.count < 2 ? nil : StatisticsEngine.mean(zip(rtts, rtts.dropFirst()).map { abs($0 - $1) })
        let successRatio = Double(rtts.count) / 3
        let score = successRatio * 100 / (1 + (median ?? 1000) / 100 + (jitter ?? 0) / 100)
        return ServerProbeResult(server: server, attempted: 3, successful: rtts.count,
                                 medianRTTMilliseconds: median, jitterMilliseconds: jitter, score: score)
    }
}
