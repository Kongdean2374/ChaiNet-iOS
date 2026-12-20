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
final class ProbeTracker {
    struct Snapshot {
        var idle: [Double]
        var download: [Double]
        var upload: [Double]
        var loadedAttempts: Int
        var loadedFailures: Int
    }

    private let lock = NSLock()
    private var phase: TestPhase = .idle
    private var rtts: [TestPhase: [Double]] = [.idle: [], .download: [], .upload: []]
    private var latest: Double?
    private var loadedAttempts = 0
    private var loadedFailures = 0

    func setPhase(_ p: TestPhase) {
        lock.lock(); phase = p; lock.unlock()
    }

    func recordSuccess(rtt: Double) {
        lock.lock()
        rtts[phase, default: []].append(rtt)
        latest = rtt
        if phase != .idle { loadedAttempts += 1 }
        lock.unlock()
    }

    func recordFailure() {
        lock.lock()
        if phase != .idle { loadedAttempts += 1; loadedFailures += 1 }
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
        return Snapshot(
            idle: rtts[.idle] ?? [],
            download: rtts[.download] ?? [],
            upload: rtts[.upload] ?? [],
            loadedAttempts: loadedAttempts,
            loadedFailures: loadedFailures
        )
    }
}

/// URLSession delegate：累計下載/上傳位元組，並在任務結束時通知 owner 補發新任務。
final class TransferDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    var onBytesReceived: ((Int64) -> Void)?
    var onBytesSent: ((Int64) -> Void)?
    var onTaskFinished: ((URLSessionTask) -> Void)?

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
}

/// 飽和壓測核心：管理下載/上傳多連線任務與探針 session。
/// 下載與上傳各維持固定條數的平行連線，任一任務結束立即補發，直到階段結束。
final class NetworkCore {
    let counter = ByteCounter()
    let tracker = ProbeTracker()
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
        ud.onBytesSent = { [counter] n in counter.addUpload(n) }
        ud.onTaskFinished = { [weak self] task in self?.uploadTaskFinished(task) }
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

    func startDownloads(connections: Int = 12) {
        lock.lock(); downloadsActive = true; lock.unlock()
        for _ in 0..<connections { spawnDownload() }
    }

    private func spawnDownload() {
        var request = URLRequest(url: Cloudflare.downloadURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = downloadSession.dataTask(with: request)
        lock.lock(); downloadTasks.append(task); lock.unlock()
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

    func startUploads(connections: Int = 12) {
        lock.lock(); uploadsActive = true; lock.unlock()
        for _ in 0..<connections { spawnUpload() }
    }

    private func spawnUpload() {
        lock.lock()
        let block = uploadBlocks[uploadBlockIndex % uploadBlocks.count]
        uploadBlockIndex += 1
        lock.unlock()

        var request = URLRequest(url: Cloudflare.uploadURL)
        request.httpMethod = "POST"
        request.httpBody = block
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let task = uploadSession.dataTask(with: request)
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
