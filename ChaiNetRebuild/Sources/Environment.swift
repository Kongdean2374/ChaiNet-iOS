import Foundation
import CoreTelephony
import Network
import UIKit

/// 環境資訊收集：僅使用 iOS 公開 API。
/// 注意：iOS 不提供 RSRP/RSRQ/SNR/頻段/PCI 等射頻參數的公開 API，本 App 不蒐集這些欄位。
enum EnvironmentCollector {
    static func deviceModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce("") { acc, element in
            guard let value = element.value as? Int8, value != 0 else { return acc }
            return acc + String(UnicodeScalar(UInt8(value)))
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
    }

    static func systemVersion() -> String {
        "iOS \(UIDevice.current.systemVersion)"
    }

    static func carrierName() -> String? {
        let info = CTTelephonyNetworkInfo()
        if let providers = info.serviceSubscriberCellularProviders {
            for (_, carrier) in providers {
                if let name = carrier.carrierName, !name.isEmpty { return name }
            }
        }
        return nil
    }

    static func radioTechnology() -> String? {
        let info = CTTelephonyNetworkInfo()
        guard let technologies = info.serviceCurrentRadioAccessTechnology else { return nil }
        for (_, tech) in technologies {
            switch tech {
            case CTRadioAccessTechnologyNRNSA: return "5G NSA"
            case CTRadioAccessTechnologyNR: return "5G SA"
            case CTRadioAccessTechnologyLTE: return "4G LTE"
            default: return tech
            }
        }
        return nil
    }

    static func batteryLevelPercent() -> Int? {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return nil }
        return Int((level * 100).rounded())
    }
}

/// 持續追蹤目前連線類型（Wi-Fi／行動網路），供測試開始時取快照。
final class ConnectionTypeMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "cc.chaihome.chainet.path")
    private let lock = NSLock()
    private var currentType = "未知"
    private var started = false

    func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        lock.unlock()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let type: String
            if path.usesInterfaceType(.wifi) {
                type = "Wi-Fi"
            } else if path.usesInterfaceType(.cellular) {
                type = "行動網路"
            } else if path.usesInterfaceType(.wiredEthernet) {
                type = "有線網路"
            } else {
                type = "其他"
            }
            self.lock.lock(); self.currentType = type; self.lock.unlock()
        }
        monitor.start(queue: queue)
    }

    func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        return currentType
    }
}
