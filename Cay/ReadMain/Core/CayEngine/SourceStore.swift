import Foundation
import CryptoKit


nonisolated final class SourceStore {
    private var values: [String: JSONValue] = [:]
    private let fileURL: URL
    private let lock = NSLock()

    init(sourceId: String) {
        let dir = AppPaths.sourceStoreDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let canonical = dir.appendingPathComponent(Self.fileName(for: sourceId))
        fileURL = canonical
        values = Self.load(sourceId: sourceId, canonical: canonical, dir: dir)
    }

    

    
    
    
    
    
    static func fileName(for sourceId: String) -> String {
        let digest = SHA256.hash(data: Data(sourceId.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined().prefix(16)
        let readable = String(safeName(sourceId).prefix(24))
        return readable.isEmpty ? "\(hex).json" : "\(readable)-\(hex).json"
    }

    
    private static func legacyFileName(for sourceId: String) -> String {
        "\(safeName(sourceId)).json"
    }

    
    static func delete(sourceId: String) {
        let dir = AppPaths.sourceStoreDirectory
        let canonical = dir.appendingPathComponent(fileName(for: sourceId))
        if FileManager.default.fileExists(atPath: canonical.path) {
            try? FileManager.default.removeItem(at: canonical)
            CayLog.info("store", "已删除书源存储文件：\(canonical.lastPathComponent)")
        }
        
        let legacy = dir.appendingPathComponent(legacyFileName(for: sourceId))
        try? FileManager.default.removeItem(at: legacy)
    }

    

    private static let claimLock = NSLock()

    
    
    
    private static func claimURL(in dir: URL) -> URL {
        dir.appendingPathComponent("legacy-claims.json")
    }

    private static func load(sourceId: String, canonical: URL, dir: URL) -> [String: JSONValue] {
        if let data = try? Data(contentsOf: canonical),
           let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            return decoded
        }

        let legacy = dir.appendingPathComponent(legacyFileName(for: sourceId))
        guard FileManager.default.fileExists(atPath: legacy.path) else { return [:] }
        guard let data = try? Data(contentsOf: legacy) else {
            CayLog.warn("store", "旧存储文件 \(legacy.lastPathComponent) 存在但读不出来，未迁移（原文件保留）。")
            return [:]
        }
        guard let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            CayLog.warn("store", "旧存储文件 \(legacy.lastPathComponent) 解析失败，未迁移（原文件保留）。")
            return [:]
        }
        guard !decoded.isEmpty else { return [:] }

        claimLock.lock()
        defer { claimLock.unlock() }
        let claimURL = self.claimURL(in: dir)
        var claims = (try? Data(contentsOf: claimURL))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]

        let owner = claims[legacyFileName(for: sourceId)]
        if let owner, owner != sourceId {
            CayLog.warn("store", """
            书源存储文件 \(legacy.lastPathComponent) 已归属另一个书源（\(owner)），
            不再迁移给 \(sourceId)，避免读到别人的数据。
            """)
            return [:]
        }
        claims[legacyFileName(for: sourceId)] = sourceId
        if let encoded = try? JSONEncoder().encode(claims) {
            try? encoded.write(to: claimURL, options: .atomic)
        }
        
        do {
            try data.write(to: canonical, options: .atomic)
            try? FileManager.default.removeItem(at: legacy)
            CayLog.info("store", "已把旧存储文件 \(legacy.lastPathComponent) 迁移到 \(canonical.lastPathComponent)")
        } catch {
            CayLog.error("store", "旧存储文件迁移失败（\(error.localizedDescription)），继续使用旧文件：\(legacy.lastPathComponent)")
            return (try? Data(contentsOf: legacy))
                .flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
        }
        return decoded
    }

    func get(_ key: String) -> JSONValue? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    func set(_ key: String, _ value: JSONValue?) {
        lock.lock(); defer { lock.unlock() }
        if let value, !value.isNull { values[key] = value } else { values.removeValue(forKey: key) }
        persistLocked()
    }

    func remove(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        values.removeValue(forKey: key)
        persistLocked()
    }

    func snapshot() -> [String: JSONValue] {
        lock.lock(); defer { lock.unlock() }
        return values
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(values) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            CayLog.error("store", "写入书源存储失败（\(error.localizedDescription)）：\(fileURL.lastPathComponent)")
        }
    }

    static func safeName(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return String(id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}

nonisolated enum AppPaths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Cay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var sourceStoreDirectory: URL { root.appendingPathComponent("stores", isDirectory: true) }
    static var sourcesFile: URL { root.appendingPathComponent("sources.json") }
    static var libraryFile: URL { root.appendingPathComponent("library.json") }
    static var settingsFile: URL { root.appendingPathComponent("settings.json") }
    static var appSettingsFile: URL { root.appendingPathComponent("app.json") }
}
