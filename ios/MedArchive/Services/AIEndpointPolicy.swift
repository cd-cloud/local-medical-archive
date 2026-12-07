import Darwin
import Foundation

/// Only parsed loopback/private IP addresses and local mDNS names are local endpoints.
enum AIEndpointPolicy {
    static func origin(_ raw: String) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        // 远程端点强制 HTTPS，仅本机回环与局域网私有地址允许明文 HTTP（如本地 Ollama）
        if scheme == "http", !isLocalHost(host) { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    static func isLocal(_ raw: String) -> Bool {
        guard origin(raw) != nil,
              let host = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else { return false }
        return isLocalHost(host)
    }

    private static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let plainHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var ipv4 = in_addr()
        if inet_pton(AF_INET, plainHost, &ipv4) == 1 {
            let value = UInt32(bigEndian: ipv4.s_addr)
            return value >> 24 == 127 || value >> 24 == 10
                || value >> 16 == 0xC0A8 || value >> 20 == 0xAC1
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, plainHost, &ipv6) == 1 {
            let bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
            return bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
                || bytes[0] & 0xFE == 0xFC // IPv6 unique local addresses
        }
        return false
    }
}
