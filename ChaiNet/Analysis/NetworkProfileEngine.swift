import Foundation

struct NetworkFingerprint: Codable, Sendable {
    var interface: String?
    var ssid: String?
    var publicIPv4Prefix: String?
    var publicIPv6Prefix: String?
    var asn: String?
    var isp: String?
    var expensive: Bool?
    var constrained: Bool?
}

struct ProfileMatch: Sendable {
    var confidence: Double
    var evidence: [String]
}

enum NetworkProfileEngine {
    static func fingerprint(_ snapshot: NetworkSnapshot) -> NetworkFingerprint {
        let prefix = snapshot.publicIPv4.flatMap { address -> String? in
            let parts = address.split(separator: ".")
            return parts.count == 4 ? parts.prefix(3).joined(separator: ".") : nil
        }
        let ipv6Prefix = snapshot.publicIPv6.map { String($0.split(separator: ":").prefix(4).joined(separator: ":")) }
        return NetworkFingerprint(interface: snapshot.interface, ssid: snapshot.ssid, publicIPv4Prefix: prefix,
                                  publicIPv6Prefix: ipv6Prefix, asn: nil, isp: nil,
                                  expensive: snapshot.expensive, constrained: snapshot.constrained)
    }

    static func match(_ lhs: NetworkFingerprint, _ rhs: NetworkFingerprint) -> ProfileMatch {
        var points = 0.0
        var possible = 0.0
        var evidence: [String] = []
        func compare<T: Equatable>(_ a: T?, _ b: T?, weight: Double, name: String) {
            guard let a, let b else { return }
            possible += weight
            if a == b { points += weight; evidence.append(name) }
        }
        compare(lhs.interface, rhs.interface, weight: 2, name: "介面")
        compare(lhs.ssid, rhs.ssid, weight: 4, name: "SSID")
        compare(lhs.publicIPv4Prefix, rhs.publicIPv4Prefix, weight: 2, name: "IPv4 網段")
        compare(lhs.publicIPv6Prefix, rhs.publicIPv6Prefix, weight: 2, name: "IPv6 前綴")
        compare(lhs.asn, rhs.asn, weight: 2, name: "ASN")
        compare(lhs.isp, rhs.isp, weight: 1, name: "ISP")
        compare(lhs.expensive, rhs.expensive, weight: 0.5, name: "計費特性")
        compare(lhs.constrained, rhs.constrained, weight: 0.5, name: "資料限制")
        // One matching interface alone cannot confidently identify the same physical network.
        return ProfileMatch(confidence: possible < 4 || evidence.count < 2 ? min(0.35, points / 14) : min(1, points / 14), evidence: evidence)
    }
}
