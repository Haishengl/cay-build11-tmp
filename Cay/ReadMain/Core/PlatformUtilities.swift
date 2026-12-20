import CFNetwork
import CryptoKit
import Foundation
import Network

// MARK: - Shared Pure Platform Utilities (Zero Cay Business Logic)

extension URL {
    /// Percent-encodes raw URL strings leniently while preserving IPv6 brackets and existing %XX escapes.
    nonisolated static func smart(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("["), !trimmed.contains("]"), let direct = URL(string: trimmed) {
            return direct
        }
        let bytes = Array(trimmed.utf8)
        let authorityEnd: Int = {
            if let range = trimmed.range(of: "://") {
                let afterScheme = range.upperBound
                if let slash = trimmed[afterScheme...].firstIndex(of: "/") {
                    return trimmed.utf8.distance(from: trimmed.startIndex, to: slash)
                }
                if let q = trimmed[afterScheme...].firstIndex(of: "?") {
                    return trimmed.utf8.distance(from: trimmed.startIndex, to: q)
                }
                return bytes.count
            }
            return 0
        }()
        let allowed: Set<UInt8> = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#@!$&'()*+,;=".utf8)
        var result = ""
        result.reserveCapacity(trimmed.count + 16)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x25, i + 2 < bytes.count, isHexByte(bytes[i + 1]), isHexByte(bytes[i + 2]) {
                result.append("%")
                result.append(Character(UnicodeScalar(bytes[i + 1])))
                result.append(Character(UnicodeScalar(bytes[i + 2])))
                i += 3
                continue
            }
            let isIPv6Bracket = (b == 0x5B || b == 0x5D) && i < authorityEnd
            if allowed.contains(b) || isIPv6Bracket {
                result.append(Character(UnicodeScalar(b)))
            } else {
                result.append(String(format: "%%%02X", b))
            }
            i += 1
        }
        return URL(string: result)
    }

    nonisolated private static func isHexByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    /// Recursively computes total regular-file bytes inside a directory.
    nonisolated func directorySizeBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: self,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }
}

extension Int64 {
    nonisolated var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

extension String {
    nonisolated func sha256Hex(prefixBytes: Int = 32) -> String {
        let digest = SHA256.hash(data: Data(self.utf8))
        let count = max(1, min(32, prefixBytes))
        return digest.prefix(count).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum DataURLDecoder {
    static func decode(_ uri: String) -> (mime: String, data: Data)? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"),
              let comma = trimmed.firstIndex(of: ",") else { return nil }
        let meta = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma])
        let payload = String(trimmed[trimmed.index(after: comma)...])
        let parts = meta.split(separator: ";").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let mime = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
        let isBase64 = parts.contains { $0.caseInsensitiveCompare("base64") == .orderedSame }
        if isBase64 {
            var cleaned = payload
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let rem = cleaned.count % 4
            if rem > 0 {
                cleaned += String(repeating: "=", count: 4 - rem)
            }
            guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else { return nil }
            return (mime, data)
        }
        let decoded = payload.removingPercentEncoding ?? payload
        guard let data = decoded.data(using: .utf8) else { return nil }
        return (mime, data)
    }
}

// MARK: - iOS System Network / VPN Monitor & Native PAC Resolver

nonisolated final class PlatformNetworkMonitor: @unchecked Sendable {
    static let shared = PlatformNetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.cay.network.monitor", qos: .utility)
    private let started = LockedState<Bool>(false)
    private let lastSignature = LockedState<String>("")

    private init() {}

    func startIfNeeded() {
        let shouldStart = started.withValue { s -> Bool in
            if s { return false }
            s = true
            return true
        }
        guard shouldStart else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let ifaces = path.availableInterfaces.map { "\($0.name):\($0.type)" }.sorted().joined(separator: ",")
            let sig = "\(path.status)|\(path.isExpensive)|\(ifaces)"
            let changed = self.lastSignature.withValue { prev -> Bool in
                if prev.isEmpty { prev = sig; return false }
                if prev == sig { return false }
                prev = sig
                return true
            }
            if changed {
                CayWebBookClient.resetNetworkProxy()
            }
        }
        monitor.start(queue: queue)
    }

    /// Pure offline CFNetwork PAC evaluator (PAC script is fetched by JVM OkHttp — ZERO Swift URLSession!).
    func evalPacJson(script: String, targetUrl: String) -> String? {
        guard !script.isEmpty, let target = URL(string: targetUrl) else { return nil }
        var err: Unmanaged<CFError>?
        guard let cfProxies = CFNetworkCopyProxiesForAutoConfigurationScript(script as CFString, target as CFURL, &err)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        var out: [[String: Any]] = []
        for entry in cfProxies {
            let rawType = (entry[kCFProxyTypeKey as String] as? String) ?? ""
            if rawType == (kCFProxyTypeNone as String) {
                out.append(["type": "direct", "host": "", "port": 0])
            } else if rawType == (kCFProxyTypeHTTP as String) || rawType == (kCFProxyTypeHTTPS as String) {
                if let host = entry[kCFProxyHostNameKey as String] as? String, !host.isEmpty,
                   let port = (entry[kCFProxyPortNumberKey as String] as? NSNumber)?.intValue, port > 0 {
                    out.append(["type": "http", "host": host, "port": port])
                }
            } else if rawType == (kCFProxyTypeSOCKS as String) {
                if let host = entry[kCFProxyHostNameKey as String] as? String, !host.isEmpty,
                   let port = (entry[kCFProxyPortNumberKey as String] as? NSNumber)?.intValue, port > 0 {
                    out.append(["type": "socks", "host": host, "port": port])
                }
            }
        }
        guard !out.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: out),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }
}
