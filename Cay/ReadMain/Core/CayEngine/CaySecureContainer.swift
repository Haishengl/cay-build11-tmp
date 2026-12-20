import Foundation
import CryptoKit

nonisolated enum CaySecureKind: Sendable {
    case source
    case tts
    case theme
    case highlight

    var magic: Data {
        switch self {
        case .source:
            return Data([0x43, 0x41, 0x59, 0x45, 0x4E, 0x43, 0x31, 0x00])
        case .tts:
            return Data([0x43, 0x41, 0x59, 0x54, 0x54, 0x53, 0x31, 0x00])
        case .theme:
            return Data([0x43, 0x41, 0x59, 0x43, 0x54, 0x58, 0x31, 0x00])
        case .highlight:
            return Data([0x43, 0x41, 0x59, 0x43, 0x54, 0x4D, 0x31, 0x00])
        }
    }

    var seed: [UInt8] {
        switch self {
        case .source:
            return Array("cay-source-v1-aes-gcm-key-2026".utf8)
        case .tts:
            return Array("cay-tts-cav-v1-aes-gcm-key-2026".utf8)
        case .theme:
            return Array("cay-theme-ctx-v1-aes-gcm-key-2026".utf8)
        case .highlight:
            return Array("cay-highlight-ctm-v1-aes-gcm-key-2026".utf8)
        }
    }

    var fileTag: String {
        switch self {
        case .source: return "cay"
        case .tts: return "cav"
        case .theme: return "ctx"
        case .highlight: return "ctm"
        }
    }

    var fileExtension: String { fileTag }

    var title: String {
        switch self {
        case .source: return "Cay 书源（.cay）"
        case .tts: return "Cay 朗读源（.cav）"
        case .theme: return "Cay 主题包（.ctx）"
        case .highlight: return "Cay 高亮规则（.ctm）"
        }
    }
}

nonisolated enum CaySecureContainerError: LocalizedError {
    case truncated
    case unsupportedVersion(UInt8)
    case tampered

    var errorDescription: String? {
        switch self {
        case .truncated:
            return "Cay 文件不完整（密文被截断）"
        case .unsupportedVersion(let v):
            return "不支持的 Cay 文件版本：\(v)，请升级 Cay"
        case .tampered:
            return "Cay 文件校验失败：文件被修改、不是 Cay 导出的，或类型与扩展名不符"
        }
    }
}

nonisolated enum CaySecureContainer {
    private static let version: UInt8 = 1

    private static func key(for kind: CaySecureKind) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(kind.seed))))
    }

    private static func authenticatedData(for kind: CaySecureKind) -> Data {
        var aad = kind.magic
        aad.append(version)
        return aad
    }

    static func seal(_ plaintext: Data, kind: CaySecureKind) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext, using: key(for: kind), authenticating: authenticatedData(for: kind))
        guard let combined = sealed.combined else { throw CaySecureContainerError.tampered }
        return combined
    }

    static func unseal(_ container: Data, kind: CaySecureKind) throws -> Data {
        guard container.count > 28 else { throw CaySecureContainerError.truncated }
        do {
            let box = try AES.GCM.SealedBox(combined: container)
            return try AES.GCM.open(box, using: key(for: kind), authenticating: authenticatedData(for: kind))
        } catch {
            throw CaySecureContainerError.tampered
        }
    }

    static func encryptFile(at url: URL, kind: CaySecureKind) throws -> URL {
        let raw = try Data(contentsOf: url)
        let sealed = try seal(raw, kind: kind)
        let out = url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(kind.fileExtension)
        try sealed.write(to: out, options: .atomic)
        return out
    }

    static func decryptData(at url: URL, kind: CaySecureKind) throws -> Data {
        let raw = try Data(contentsOf: url)
        return try unseal(raw, kind: kind)
    }

    static func decryptFile(at url: URL, kind: CaySecureKind, pathExtension ext: String) throws -> URL {
        let plaintext = try decryptData(at: url, kind: kind)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cay_\(kind.fileTag)_import_\(UUID().uuidString).\(ext)")
        try plaintext.write(to: temp, options: .atomic)
        return temp
    }

    static func encryptData(_ plaintext: Data, kind: CaySecureKind, fileName: String) throws -> URL {
        let sealed = try seal(plaintext, kind: kind)
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent(fileName).appendingPathExtension(kind.fileExtension)
        try? FileManager.default.removeItem(at: out)
        try sealed.write(to: out, options: .atomic)
        return out
    }
}
