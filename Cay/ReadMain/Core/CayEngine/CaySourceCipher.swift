import Foundation
import CryptoKit

nonisolated enum CaySourceCipherError: LocalizedError {
    case truncated
    case unsupportedVersion(UInt8)
    case tampered

    var errorDescription: String? {
        switch self {
        case .truncated:
            return "加密书源文件不完整（密文被截断）"
        case .unsupportedVersion(let v):
            return "不支持的加密书源版本：\(v)，请升级 Cay"
        case .tampered:
            return "加密书源校验失败：文件被修改、不是 Cay 导出的书源，或类型与扩展名不符"
        }
    }
}

nonisolated enum CaySourceCipher {
    static let magic = Data([0x43, 0x41, 0x59, 0x45, 0x4E, 0x43, 0x31, 0x00])

    private static let legacyVersion: UInt8 = 1
    private static let legacySeed: [UInt8] = [
        0x63, 0x61, 0x79, 0x2D, 0x73, 0x6F, 0x75, 0x72,
        0x63, 0x65, 0x2D, 0x76, 0x31, 0x2D, 0x61, 0x65,
        0x73, 0x2D, 0x67, 0x63, 0x6D, 0x2D, 0x6B, 0x65,
        0x79, 0x2D, 0x32, 0x30, 0x32, 0x36
    ]

    private static var legacyKey: SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(legacySeed))))
    }

    private static var legacyAuthenticatedData: Data {
        var aad = magic
        aad.append(legacyVersion)
        return aad
    }

    static func isEncrypted(_ data: Data) -> Bool {
        data.count >= magic.count && data.prefix(magic.count) == magic
    }

    static func seal(_ plaintext: Data) throws -> Data {
        try CaySecureContainer.seal(plaintext, kind: .source)
    }

    static func unseal(_ container: Data) throws -> Data {
        if isEncrypted(container) {
            return try unsealLegacy(container)
        }
        return try CaySecureContainer.unseal(container, kind: .source)
    }

    private static func unsealLegacy(_ container: Data) throws -> Data {
        let headerSize = magic.count + 1
        guard container.count > headerSize + 28 else { throw CaySourceCipherError.truncated }
        let v = container[magic.count]
        guard v == legacyVersion else { throw CaySourceCipherError.unsupportedVersion(v) }
        let combined = container.dropFirst(headerSize)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: legacyKey, authenticating: legacyAuthenticatedData)
        } catch {
            throw CaySourceCipherError.tampered
        }
    }
}
