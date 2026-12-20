import Foundation

/// Cloudflare 測速端點（與 speed.cloudflare.com 相同來源）。
/// speed.cloudflare.com 為 Anycast，連線會自動路由到最近的 PoP；
/// 實際落點（colo／城市）由 /meta 取得並記錄在報告中，即「自動選擇的伺服器」。
enum Cloudflare {
    static let downloadURL = URL(string: "https://speed.cloudflare.com/__down?bytes=25000000")!
    static let uploadURL = URL(string: "https://speed.cloudflare.com/__up")!
    static let pingURL = URL(string: "https://speed.cloudflare.com/__ping")!
    static let metaURL = URL(string: "https://speed.cloudflare.com/meta")!
    static let locationsURL = URL(string: "https://speed.cloudflare.com/locations")!
}

struct CFMeta: Decodable {
    var colo: String?
    var city: String?
    var country: String?
}

private struct CFLocation: Decodable {
    var iata: String?
    var city: String?
    var country: String?
}

enum CloudflareAPI {
    /// 取得本次連線的 PoP 資訊；/meta 缺城市時用 /locations 以 colo 代碼補上。
    /// 失敗傳回 nil（非致命，報告中伺服器欄位留空）。
    static func fetchMeta() async -> CFMeta? {
        do {
            let (data, _) = try await URLSession.shared.data(from: Cloudflare.metaURL)
            var meta = try JSONDecoder().decode(CFMeta.self, from: data)
            if meta.city == nil, let colo = meta.colo,
               let (locData, _) = try? await URLSession.shared.data(from: Cloudflare.locationsURL),
               let locations = try? JSONDecoder().decode([CFLocation].self, from: locData),
               let match = locations.first(where: { $0.iata == colo }) {
                meta.city = match.city
                if meta.country == nil { meta.country = match.country }
            }
            return meta
        } catch {
            return nil
        }
    }
}

/// 傳輸位元組計數器（thread-safe）。
final class ByteCounter {
    private let lock = NSLock()
    private var down: Int64 = 0
    private var up: Int64 = 0

    func addDownload(_ n: Int64) { lock.lock(); down += n; lock.unlock() }
    func addUpload(_ n: Int64) { lock.lock(); up += n; lock.unlock() }
    func totals() -> (down: Int64, up: Int64) {
        lock.lock(); defer { lock.unlock() }
        return (down, up)
    }
}

/// 延遲探針結果收集器（thread-safe）。
/// 探針在飽和期間以獨立連線持續發送，結果依當下階段分桶。
/// v2：嘗試／失敗次數改為依階段分開記錄，丟包估算可分下載負載／上傳負載兩組；
/// 合併值（loadedAttempts／loadedFailures）由分桶加總得出，維持 v1 行為。
final class ProbeTracker {
    struct Snapshot {
        var idle: [Double]
        var download: [Double]
        var upload: [Double]
        var loadedAttempts: Int
        var loadedFailures: Int
        var downloadAttempts: Int
        var downloadFailures: Int
        var uploadAttempts: Int
        var uploadFailures: Int
    }

    private let lock = NSLock()
    private var phase: TestPhase = .idle
    private var rtts: [TestPhase: [Double]] = [:]
    private var latest: Double?
    private var attempts: [TestPhase: Int] = [:]
    private var failures: [TestPhase: Int] = [:]

    func setPhase(_ p: TestPhase) {
        lock.lock(); phase = p; lock.unlock()
    }

    func recordSuccess(rtt: Double) {
        lock.lock()
        rtts[phase, default: []].append(rtt)
        latest = rtt
        if phase != .idle { attempts[phase, default: 0] += 1 }
        lock.unlock()
    }

    func recordFailure() {
        lock.lock()
        if phase != .idle {
            attempts[phase, default: 0] += 1
            failures[phase, default: 0] += 1
        }
        lock.unlock()
    }

    func latestRtt() -> Double? {
        lock.lock(); defer { lock.unlock() }
        return latest
    }

    /// 目前階段的抖動（相鄰 RTT 差絕對值平均）。
    func currentJitter() -> Double {
        lock.lock(); let values = rtts[phase] ?? []; lock.unlock()
        return ProbeTracker.jitter(of: values)
    }

    static func jitter(of values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        var sum = 0.0
        for i in 1..<values.count { sum += abs(values[i] - values[i - 1]) }
        return sum / Double(values.count - 1)
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        let downAtt = attempts[.download] ?? 0
        let downFail = failures[.download] ?? 0
        let upAtt = attempts[.upload] ?? 0
        let upFail = failures[.upload] ?? 0
        return Snapshot(
            idle: rtts[.idle] ?? [],
            download: rtts[.download] ?? [],
            upload: rtts[.upload] ?? [],
            loadedAttempts: downAtt + upAtt,
            loadedFailures: downFail + upFail,
            downloadAttempts: downAtt,
            downloadFailures: downFail,
            uploadAttempts: upAtt,
            uploadFailures: upFail
        )
    }
}

/// URLSessionTaskMetrics 收集器（thread-safe）。
/// 依任務標籤（taskDescription）分組，拆解每次 transaction 的
/// DNS 查詢／TCP 連線／TLS 握手／TTFB，並記錄實際協商的傳輸協定。
final class MetricsStore {
    private struct Entry {
        var dns: [Double] = []
        var tcp: [Double] = []
        var tls: [Double] = []
        var ttfb: [Double] = []
        var total: [Double] = []
        var protocols: [String] = []
        var count = 0
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func record(key: String?, metrics: URLSessionTaskMetrics) {
        guard let key, !key.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var entry = entries[key] ?? Entry()
        for tx in metrics.transactionMetrics {
            entry.count += 1
            func ms(_ start: Date?, _ end: Date?) -> Double? {
                guard let start, let end else { return nil }
                return end.timeIntervalSince(start) * 1000
            }
            if let v = ms(tx.domainLookupStartDate, tx.domainLookupEndDate) { entry.dns.append(v) }
            if let v = ms(tx.connectStartDate, tx.connectEndDate) { entry.tcp.append(v) }
            if let v = ms(tx.secureConnectionStartDate, tx.secureConnectionEndDate) { entry.tls.append(v) }
            if let v = ms(tx.requestStartDate, tx.responseStartDate) { entry.ttfb.append(v) }
            if let v = ms(tx.requestStartDate, tx.responseEndDate) { entry.total.append(v) }
            if let p = tx.networkProtocolName { entry.protocols.append(p) }
        }
        entries[key] = entry
    }

    /// 取出並清除指定標籤的彙總（階段結束時呼叫）；無資料時傳回 nil。
    func drain(_ key: String) -> TaskTiming? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries.removeValue(forKey: key), entry.count > 0 else { return nil }
        func avg(_ values: [Double]) -> Double? {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        var dominant: String? = nil
        if !entry.protocols.isEmpty {
            let counts = Dictionary(grouping: entry.protocols, by: { $0 }).mapValues(\.count)
            if let raw = counts.max(by: { $0.value < $1.value })?.key {
                dominant = MetricsStore.displayProtocol(raw)
            }
        }
        return TaskTiming(
            taskCount: entry.count,
            dnsMs: avg(entry.dns),
            tcpMs: avg(entry.tcp),
            tlsMs: avg(entry.tls),
            ttfbMs: avg(entry.ttfb),
            totalMs: avg(entry.total),
            negotiatedProtocol: dominant
        )
    }

    static func displayProtocol(_ raw: String) -> String {
        switch raw {
        case "h2": return "HTTP/2"
        case "h3": return "HTTP/3"
        case "http/1.1": return "HTTP/1.1"
        case "http/1.0": return "HTTP/1.0"
        default: return raw
        }
    }
}

/// 探針專用 task delegate：把每次探針任務的 metrics 交給 MetricsStore（標籤固定為 "probe"）。
final class ProbeMetricsDelegate: NSObject, URLSessionTaskDelegate {
    private let store: MetricsStore
    init(store: MetricsStore) { self.store = store }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        store.record(key: "probe", metrics: metrics)
    }
}

/// URLSession delegate：累計下載/上傳位元組、在任務結束時通知 owner 補發新任務，
/// 並把 task metrics 交給 MetricsStore（依 taskDescription 分組）。
/// 注意：位元組回調只做 thread-safe 計數器累加，不在此 publish 任何 UI 狀態。
final class TransferDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    var onBytesReceived: ((Int64) -> Void)?
    var onBytesSent: ((Int64) -> Void)?
    var onTaskFinished: ((URLSessionTask) -> Void)?
    var metricsStore: MetricsStore?

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        onBytesReceived?(Int64(data.count))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onBytesSent?(bytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onTaskFinished?(task)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        metricsStore?.record(key: task.taskDescription, metrics: metrics)
    }
}

/// 飽和壓測核心：管理下載/上傳多連線任務與探針 session。
/// 下載與上傳各維持固定條數的平行連線，任一任務結束立即補發，直到階段結束。
final class NetworkCore {
    let counter = ByteCounter()
    let tracker = ProbeTracker()
    let metrics = MetricsStore()
    let probeSession: URLSession

    private let downloadDelegate: TransferDelegate
    private let uploadDelegate: TransferDelegate
    private let downloadSession: URLSession
    private let uploadSession: URLSession
    private let uploadBlocks: [Data]

    private let lock = NSLock()
    private var downloadTasks: [URLSessionDataTask] = []
    private var uploadTasks: [URLSessionDataTask] = []
    private var downloadsActive = false
    private var uploadsActive = false
    private var uploadBlockIndex = 0
    /// 目前下載／上傳任務的 metrics 標籤（單流與飽和分開記錄）
    private var downloadTag = "sat-download"
    private var uploadTag = "sat-upload"

    init() {
        // 上傳用不可壓縮的隨機資料（4 塊 × 5MB 輪替），避免任何壓縮造假。
        uploadBlocks = (0..<4).map { _ in NetworkCore.makeRandomData(size: 5_000_000) }

        let dd = TransferDelegate()
        let ud = TransferDelegate()
        downloadDelegate = dd
        uploadDelegate = ud

        let dConfig = URLSessionConfiguration.ephemeral
        dConfig.httpMaximumConnectionsPerHost = 24
        dConfig.timeoutIntervalForRequest = 600
        dConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        downloadSession = URLSession(configuration: dConfig, delegate: dd, delegateQueue: nil)

        let uConfig = URLSessionConfiguration.ephemeral
        uConfig.httpMaximumConnectionsPerHost = 24
        uConfig.timeoutIntervalForRequest = 600
        uConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        uploadSession = URLSession(configuration: uConfig, delegate: ud, delegateQueue: nil)

        let pConfig = URLSessionConfiguration.ephemeral
        pConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        probeSession = URLSession(configuration: pConfig)

        dd.onBytesReceived = { [counter] n in counter.addDownload(n) }
        dd.onTaskFinished = { [weak self] task in self?.downloadTaskFinished(task) }
        dd.metricsStore = metrics
        ud.onBytesSent = { [counter] n in counter.addUpload(n) }
        ud.onTaskFinished = { [weak self] task in self?.uploadTaskFinished(task) }
        ud.metricsStore = metrics
    }

    static func makeRandomData(size: Int) -> Data {
        var data = Data(count: size)
        data.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                arc4random_buf(base, size)
            }
        }
        return data
    }

    // MARK: - 下載

    func startDownloads(connections: Int = 12, tag: String = "sat-download") {
        lock.lock(); downloadsActive = true; downloadTag = tag; lock.unlock()
        for _ in 0..<connections { spawnDownload() }
    }

    private func spawnDownload() {
        var request = URLRequest(url: Cloudflare.downloadURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = downloadSession.dataTask(with: request)
        lock.lock()
        task.taskDescription = downloadTag
        downloadTasks.append(task)
        lock.unlock()
        task.resume()
    }

    private func downloadTaskFinished(_ task: URLSessionTask) {
        lock.lock()
        downloadTasks.removeAll { $0 === task }
        let active = downloadsActive
        lock.unlock()
        if active { spawnDownload() }
    }

    func stopDownloads() {
        lock.lock()
        downloadsActive = false
        let tasks = downloadTasks
        downloadTasks = []
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    // MARK: - 上傳

    func startUploads(connections: Int = 12, tag: String = "sat-upload") {
        lock.lock(); uploadsActive = true; uploadTag = tag; lock.unlock()
        for _ in 0..<connections { spawnUpload() }
    }

    private func spawnUpload() {
        lock.lock()
        let block = uploadBlocks[uploadBlockIndex % uploadBlocks.count]
        uploadBlockIndex += 1
        let tag = uploadTag
        lock.unlock()

        var request = URLRequest(url: Cloudflare.uploadURL)
        request.httpMethod = "POST"
        request.httpBody = block
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let task = uploadSession.dataTask(with: request)
        task.taskDescription = tag
        lock.lock(); uploadTasks.append(task); lock.unlock()
        task.resume()
    }

    private func uploadTaskFinished(_ task: URLSessionTask) {
        lock.lock()
        uploadTasks.removeAll { $0 === task }
        let active = uploadsActive
        lock.unlock()
        if active { spawnUpload() }
    }

    func stopUploads() {
        lock.lock()
        uploadsActive = false
        let tasks = uploadTasks
        uploadTasks = []
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    func stopAll() {
        stopDownloads()
        stopUploads()
    }
}
