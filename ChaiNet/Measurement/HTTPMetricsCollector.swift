import Foundation

struct HTTPTransactionMetric: Codable, Sendable {
    var host: String?
    var dnsMilliseconds: Double?
    var connectMilliseconds: Double?
    var tlsMilliseconds: Double?
    var requestMilliseconds: Double?
    var ttfbMilliseconds: Double?
    var responseMilliseconds: Double?
    var networkProtocol: String?
    var reusedConnection: Bool
    var proxyConnection: Bool
    var localAddress: String?
    var remoteAddress: String?
    var remotePort: Int?
    var cellular: Bool
    var expensive: Bool
    var constrained: Bool
    var multipath: Bool
}

actor HTTPMetricsStore {
    private var values: [HTTPTransactionMetric] = []
    func append(_ entries: [HTTPTransactionMetric]) {
        values.append(contentsOf: entries)
        // Retain enough representative transactions without unbounded per-request growth.
        if values.count > 5_000 { values.removeFirst(values.count - 5_000) }
    }
    func snapshot() -> [HTTPTransactionMetric] { values }
}

final class HTTPMetricsCollector: NSObject, URLSessionTaskDelegate {
    let store = HTTPMetricsStore()

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let entries = metrics.transactionMetrics.map { item in
            HTTPTransactionMetric(host: item.request.url?.host,
                                  dnsMilliseconds: Self.duration(item.domainLookupStartDate, item.domainLookupEndDate),
                                  connectMilliseconds: Self.duration(item.connectStartDate, item.connectEndDate),
                                  tlsMilliseconds: Self.duration(item.secureConnectionStartDate, item.secureConnectionEndDate),
                                  requestMilliseconds: Self.duration(item.requestStartDate, item.requestEndDate),
                                  ttfbMilliseconds: Self.duration(item.requestEndDate, item.responseStartDate),
                                  responseMilliseconds: Self.duration(item.responseStartDate, item.responseEndDate),
                                  networkProtocol: item.networkProtocolName, reusedConnection: item.isReusedConnection,
                                  proxyConnection: item.isProxyConnection, localAddress: item.localAddress,
                                  remoteAddress: item.remoteAddress, remotePort: item.remotePort,
                                  cellular: item.isCellular, expensive: item.isExpensive,
                                  constrained: item.isConstrained, multipath: item.isMultipath)
        }
        Task { await store.append(entries) }
    }

    private static func duration(_ from: Date?, _ to: Date?) -> Double? {
        guard let from, let to else { return nil }
        return max(0, to.timeIntervalSince(from) * 1_000)
    }
}
