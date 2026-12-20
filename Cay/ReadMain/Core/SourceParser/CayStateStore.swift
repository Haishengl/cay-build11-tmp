import CommonCrypto
import Foundation

/// Single source of truth for all Cay book-source engine persistent state (Cookies + KV Cache + LoginInfo + SourceVariables).
///
/// Backed by `SQLiteDatabase` (`CayStateStore.sqlite`, WAL mode) with:
/// - strict persistent vs. session cookie isolation (`cookie.get` never leaks session cookies back into SQLite),
/// - bounded byte-budget LRU hot cache for KV reads (zero unbounded full-table memory mirror),
/// - B-tree range prefix deletes & indexed deadline expiration cleanup,
/// - cross-device `userInfo_*` re-encryption on backup restore (`__cay_meta__.androidId`).
nonisolated final class CayStateStore: @unchecked Sendable {
    static let shared = CayStateStore()

    private static let snapshotMetaKey = CayStoragePaths.snapshotMetaKey
    private static let maxHotCacheBytes = 4 * 1024 * 1024
    private static let maxHotCacheEntryBytes = 32 * 1024

    private struct KVEntry {
        let value: String
        let deadline: Int64
        let byteCost: Int
    }

    /// Bounded byte-budget LRU cache guarded by `CayStateStore.lock`.
    private final class BoundedKVCache {
        private var entries: [String: KVEntry] = [:]
        private var accessTick: [String: UInt64] = [:]
        private var tick: UInt64 = 0
        private var totalBytes: Int = 0
        private let maxTotalBytes: Int
        private let maxEntryBytes: Int

        init(maxTotalBytes: Int, maxEntryBytes: Int) {
            self.maxTotalBytes = maxTotalBytes
            self.maxEntryBytes = maxEntryBytes
        }

        func get(_ key: String) -> KVEntry? {
            guard let hit = entries[key] else { return nil }
            tick &+= 1
            accessTick[key] = tick
            return hit
        }

        func put(_ key: String, value: String, deadline: Int64) {
            let cost = key.utf8.count + value.utf8.count
            if cost > maxEntryBytes {
                remove(key)
                return
            }
            if let old = entries[key] {
                totalBytes -= old.byteCost
            }
            entries[key] = KVEntry(value: value, deadline: deadline, byteCost: cost)
            tick &+= 1
            accessTick[key] = tick
            totalBytes += cost
            evictIfNeeded()
        }

        func remove(_ key: String) {
            if let old = entries.removeValue(forKey: key) {
                totalBytes -= old.byteCost
            }
            accessTick.removeValue(forKey: key)
        }

        func removePrefix(_ prefix: String) {
            if prefix.isEmpty {
                removeAll()
                return
            }
            let keysToRemove = entries.keys.filter { $0.hasPrefix(prefix) }
            for k in keysToRemove { remove(k) }
        }

        func removeExpired(nowMs: Int64) {
            let expired = entries.compactMap { (k, v) in
                (v.deadline != 0 && v.deadline <= nowMs) ? k : nil
            }
            for k in expired { remove(k) }
        }

        func removeAll() {
            entries.removeAll(keepingCapacity: false)
            accessTick.removeAll(keepingCapacity: false)
            totalBytes = 0
        }

        var count: Int { entries.count }

        private func evictIfNeeded() {
            guard totalBytes > maxTotalBytes else { return }
            let ordered = accessTick.sorted { $0.value < $1.value }
            for (k, _) in ordered where totalBytes > maxTotalBytes {
                remove(k)
            }
        }
    }

    /// Serializes SQLite write transactions and RMW cookie merges (outer lock).
    private let dbLock = NSLock()
    /// Microsecond lock guarding in-memory cookie & hot KV mirrors (inner lock; strict order `dbLock -> cacheLock`).
    private let cacheLock = NSLock()
    private let database: SQLiteDatabase?
    /// Small persistent cookie mirror kept strictly consistent with SQLite `cookies` table.
    private var cookies: [String: String] = [:]
    /// In-memory RFC 6265 non-persistent session cookies (never persisted to SQLite).
    private var sessionCookies: [String: String] = [:]
    /// Bounded hot KV cache (<= 4 MB total, <= 32 KB per entry); large values read straight from SQLite.
    private let kvCache = BoundedKVCache(
        maxTotalBytes: CayStateStore.maxHotCacheBytes,
        maxEntryBytes: CayStateStore.maxHotCacheEntryBytes
    )
    private let isSharedInstance: Bool
    private let deviceIdProvider: @Sendable () -> String

    let databaseURL: URL

    static var defaultDatabaseURL: URL {
        CayStoragePaths.stateStoreDatabaseURL
    }

    init(
        databaseURL: URL = CayStateStore.defaultDatabaseURL,
        deviceIdProvider: @escaping @Sendable () -> String = { JSBridgeDeviceIdentifier.value ?? "cay-ios-device" }
    ) {
        self.databaseURL = databaseURL
        self.isSharedInstance = (databaseURL == CayStateStore.defaultDatabaseURL)
        self.deviceIdProvider = deviceIdProvider

        var opened: SQLiteDatabase?
        do {
            let db = try SQLiteDatabase(databaseURL: databaseURL)
            try Self.runMigrations(on: db)
            opened = db
        } catch {
            Logger.error("[CayStateStore] Failed to initialize SQLite DB at \(databaseURL.path): \(error)")
        }
        self.database = opened

        if let db = opened {
            loadCookiesMirror(db: db)
            if isSharedInstance {
                db.enqueueWrite { [weak self] _ in
                    self?.clearExpiredKV()
                }
            }
        }
    }

    // MARK: - Schema Migrations

    private static func runMigrations(on db: SQLiteDatabase) throws {
        try db.migrate(steps: [
            (version: 1, apply: { db in
                try db.exec("""
                    CREATE TABLE IF NOT EXISTS cookies (
                        domain TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS kv_cache (
                        k TEXT PRIMARY KEY,
                        v TEXT NOT NULL,
                        deadline INTEGER NOT NULL
                    );
                    CREATE TABLE IF NOT EXISTS meta (
                        k TEXT PRIMARY KEY,
                        v TEXT NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_kv_cache_deadline
                        ON kv_cache(deadline) WHERE deadline != 0;
                    """)
            }),
            (version: 2, apply: { db in
                // Ensure deadline index exists even for pre-v2 databases created without user_version.
                try db.exec("""
                    CREATE INDEX IF NOT EXISTS idx_kv_cache_deadline
                        ON kv_cache(deadline) WHERE deadline != 0;
                    """)
                // Clean up obsolete "0_" sourceKey prefixes that could only originate from legacy Swift code.
                let obsoletePrefixes = [
                    "v_0_", "sourceVariable_0_", "loginInfo_0_", "loginHeader_0_",
                    "userInfo_0_", "explore_0_", "exploreKinds_0_", "infoMap_0_"
                ]
                for prefix in obsoletePrefixes {
                    try deletePrefixRows(db: db, prefix: prefix)
                }
            }),
            (version: 3, apply: { db in
                // `meta` 表原本只用于标记 legacy JSON 迁移是否完成；该迁移链路已随 JVM 化一并移除，
                // 这里把孤儿表清掉（备份快照的元数据走 JSON 导出，不落此表）。
                try db.exec("DROP TABLE IF EXISTS meta;")
            })
        ])
    }

    private func loadCookiesMirror(db: SQLiteDatabase) {
        do {
            let rows = try db.query("SELECT domain, value FROM cookies;") { row in
                (row.text(0) ?? "", row.text(1) ?? "")
            }
            cacheLock.lock()
            cookies.removeAll(keepingCapacity: true)
            for (d, v) in rows where !d.isEmpty && !v.isEmpty {
                cookies[d] = v
            }
            cacheLock.unlock()
        } catch {
            Logger.error("[CayStateStore] Failed to load cookies mirror: \(error)")
        }
    }

    // MARK: - Maintenance

    func performBackgroundMaintenance() {
        clearExpiredKV()
        database?.checkpoint(truncate: false)
    }

    func checkpoint(truncate: Bool = false) {
        database?.checkpoint(truncate: truncate)
    }

    // MARK: - Typed Swift API (Cookies)

    /// Returns stored cookies for `domain`.
    /// Pass `includeSession: false` for persistent-only reads (`CookieDao.get` / `CookieManager.getCookieNoSession` /
    /// `CookiePersistenceService.replaceCookies`) so RFC 6265 session cookies are NEVER accidentally persisted to SQLite.
    func getCookie(domain: String, includeSession: Bool = true) -> String? {
        guard !domain.isEmpty else { return nil }
        cacheLock.lock()
        let persistent = cookies[domain] ?? ""
        let session = includeSession ? (sessionCookies[domain] ?? "") : ""
        cacheLock.unlock()
        if persistent.isEmpty && session.isEmpty { return nil }
        if session.isEmpty { return persistent }
        if persistent.isEmpty { return session }
        return CookiePersistenceService.mergeTwoCookies(persistent, with: session)
    }

    func setSessionCookie(domain: String, value: String) {
        guard !domain.isEmpty else { return }
        cacheLock.lock()
        if value.isEmpty {
            sessionCookies.removeValue(forKey: domain)
        } else {
            sessionCookies[domain] = value
        }
        cacheLock.unlock()
    }

    func deleteSessionCookie(domain: String) {
        guard !domain.isEmpty else { return }
        cacheLock.lock()
        sessionCookies.removeValue(forKey: domain)
        cacheLock.unlock()
    }

    func setCookie(domain: String, value: String, notifyJvm: Bool = true) {
        guard !domain.isEmpty else { return }
        if value.isEmpty {
            deleteCookie(domain: domain, notifyJvm: notifyJvm)
            return
        }
        cacheLock.lock()
        let unchanged = (cookies[domain] == value)
        cacheLock.unlock()
        if unchanged { return }
        dbLock.lock()
        if let database {
            do {
                try database.execute(
                    "INSERT OR REPLACE INTO cookies (domain, value) VALUES (?, ?);",
                    [.text(domain), .text(value)]
                )
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] setCookie failed for \(domain): \(error)")
                return
            }
        }
        cacheLock.lock()
        cookies[domain] = value
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCookieDomain": domain])
        }
    }

    /// Atomically merges `incoming` cookie string into existing persistent cookies for `domain` and persists
    /// (or deletes atomically under the same `dbLock` if the merged result is empty).
    func mergeAndSetCookie(
        domain: String,
        incoming: String,
        notifyJvm: Bool = true,
        merge: (String, String) -> String
    ) {
        guard !domain.isEmpty else { return }
        dbLock.lock()
        cacheLock.lock()
        let existing = cookies[domain] ?? ""
        cacheLock.unlock()

        let merged = merge(existing, incoming)
        if !merged.isEmpty && merged == existing {
            dbLock.unlock()
            return
        }
        if merged.isEmpty {
            if let database {
                do {
                    try database.execute("DELETE FROM cookies WHERE domain = ?;", [.text(domain)])
                } catch {
                    dbLock.unlock()
                    Logger.error("[CayStateStore] mergeAndSetCookie delete failed for \(domain): \(error)")
                    return
                }
            }
            cacheLock.lock()
            cookies.removeValue(forKey: domain)
            sessionCookies.removeValue(forKey: domain)
            cacheLock.unlock()
            dbLock.unlock()
        } else {
            if let database {
                do {
                    try database.execute(
                        "INSERT OR REPLACE INTO cookies (domain, value) VALUES (?, ?);",
                        [.text(domain), .text(merged)]
                    )
                } catch {
                    dbLock.unlock()
                    Logger.error("[CayStateStore] mergeAndSetCookie failed for \(domain): \(error)")
                    return
                }
            }
            cacheLock.lock()
            cookies[domain] = merged
            cacheLock.unlock()
            dbLock.unlock()
        }
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCookieDomain": domain])
        }
    }

    func deleteCookie(domain: String, notifyJvm: Bool = true) {
        guard !domain.isEmpty else { return }
        dbLock.lock()
        if let database {
            do {
                try database.execute("DELETE FROM cookies WHERE domain = ?;", [.text(domain)])
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] deleteCookie failed for \(domain): \(error)")
                return
            }
        }
        cacheLock.lock()
        cookies.removeValue(forKey: domain)
        sessionCookies.removeValue(forKey: domain)
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCookieDomain": domain])
        }
    }

    func deleteOkHttpCookies(notifyJvm: Bool = true) {
        dbLock.lock()
        if let database {
            do {
                try database.execute("DELETE FROM cookies WHERE instr(domain, '|') > 0;")
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] deleteOkHttpCookies failed: \(error)")
                return
            }
        }
        cacheLock.lock()
        cookies = cookies.filter { !$0.key.contains("|") }
        sessionCookies = sessionCookies.filter { !$0.key.contains("|") }
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictAllCookieMemory": true])
        }
    }

    func clearAllCookies(notifyJvm: Bool = true) {
        dbLock.lock()
        if let database {
            do {
                try database.execute("DELETE FROM cookies;")
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] clearAllCookies failed: \(error)")
                return
            }
        }
        cacheLock.lock()
        cookies.removeAll()
        sessionCookies.removeAll()
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictAllCookieMemory": true])
        }
    }

    func allCookies() -> [String: String] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cookies
    }

    func importAllCookies(_ map: [String: String], notifyJvm: Bool = true) {
        let cleaned = map.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        dbLock.lock()
        if let database {
            do {
                try database.inTransaction { db in
                    try db.execute("DELETE FROM cookies;")
                    for (k, v) in cleaned {
                        try db.execute(
                            "INSERT OR REPLACE INTO cookies (domain, value) VALUES (?, ?);",
                            [.text(k), .text(v)]
                        )
                    }
                }
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] importAllCookies failed: \(error)")
                return
            }
        }
        cacheLock.lock()
        cookies = cleaned
        sessionCookies.removeAll()
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictAllCookieMemory": true])
        }
    }

    // MARK: - Typed Swift API (KV Cache / LoginInfo / SourceVariables)

    private var kvMutationVersion: UInt64 = 0

    func getKV(key: String, nowMs: Int64? = nil) -> (value: String, deadline: Int64)? {
        guard !key.isEmpty else { return nil }
        let now = nowMs ?? Self.currentTimeMillis()

        cacheLock.lock()
        if let cached = kvCache.get(key) {
            if cached.deadline != 0 && cached.deadline <= now {
                kvCache.remove(key)
                kvMutationVersion &+= 1
                cacheLock.unlock()
                database?.enqueueWrite { db in
                    _ = try? db.execute("DELETE FROM kv_cache WHERE k = ? AND deadline != 0 AND deadline <= ?;", [.text(key), .int(now)])
                }
                return nil
            }
            cacheLock.unlock()
            return (cached.value, cached.deadline)
        }
        let versionBeforeRead = kvMutationVersion
        cacheLock.unlock()

        guard let database else { return nil }
        do {
            let fetched: (String, Int64)? = try database.queryOne(
                "SELECT v, deadline FROM kv_cache WHERE k = ?;",
                [.text(key)],
                map: { row -> (String, Int64)? in
                    guard let v = row.text(0) else { return nil }
                    return (v, row.int64(1))
                }
            ) ?? nil
            guard let (value, deadline) = fetched else {
                return nil
            }
            if deadline != 0 && deadline <= now {
                cacheLock.lock()
                let shouldDelete = (kvMutationVersion == versionBeforeRead)
                if shouldDelete {
                    kvCache.remove(key)
                    kvMutationVersion &+= 1
                }
                cacheLock.unlock()
                if shouldDelete {
                    database.enqueueWrite { db in
                        _ = try? db.execute("DELETE FROM kv_cache WHERE k = ? AND deadline != 0 AND deadline <= ?;", [.text(key), .int(now)])
                    }
                }
                return nil
            }
            cacheLock.lock()
            // Only populate hot cache if no concurrent KV mutation occurred during the unlocked SQLite read.
            if kvMutationVersion == versionBeforeRead {
                kvCache.put(key, value: value, deadline: deadline)
            }
            cacheLock.unlock()
            return (value, deadline)
        } catch {
            Logger.error("[CayStateStore] getKV failed for \(key): \(error)")
            return nil
        }
    }

    func setKV(key: String, value: String, deadline: Int64 = 0, notifyJvm: Bool = true) {
        guard !key.isEmpty else { return }
        cacheLock.lock()
        let unchanged = kvCache.get(key).map { $0.value == value && $0.deadline == deadline } ?? false
        cacheLock.unlock()
        if unchanged { return }
        dbLock.lock()
        if let database {
            do {
                try database.execute(
                    "INSERT OR REPLACE INTO kv_cache (k, v, deadline) VALUES (?, ?, ?);",
                    [.text(key), .text(value), .int(deadline)]
                )
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] setKV failed for \(key): \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.put(key, value: value, deadline: deadline)
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCacheKey": key])
        }
    }

    func deleteKV(key: String, notifyJvm: Bool = true) {
        guard !key.isEmpty else { return }
        dbLock.lock()
        if let database {
            do {
                try database.execute("DELETE FROM kv_cache WHERE k = ?;", [.text(key)])
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] deleteKV failed for \(key): \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.remove(key)
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCacheKey": key])
        }
    }

    func deleteKVPrefix(_ prefix: String, notifyJvm: Bool = true) {
        dbLock.lock()
        if let database {
            do {
                if prefix.isEmpty {
                    try database.execute("DELETE FROM kv_cache;")
                } else {
                    try Self.deletePrefixRows(db: database, prefix: prefix)
                }
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] deleteKVPrefix failed for '\(prefix)': \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.removePrefix(prefix)
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCachePrefix": prefix])
        }
    }

    func clearExpiredKV(nowMs: Int64? = nil) {
        let now = nowMs ?? Self.currentTimeMillis()
        dbLock.lock()
        if let database {
            do {
                try database.execute(
                    "DELETE FROM kv_cache WHERE deadline != 0 AND deadline <= ?;",
                    [.int(now)]
                )
            } catch {
                Logger.error("[CayStateStore] clearExpiredKV failed: \(error)")
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.removeExpired(nowMs: now)
        cacheLock.unlock()
        dbLock.unlock()
    }

    /// Exports all non-expired `kv_cache` rows as legacy-compatible JSON (`{"key":{"value":...,"deadline":...}}`)
    /// plus `__cay_meta__.androidId` so `userInfo_*` login credentials re-encrypt cleanly on cross-device restores.
    func exportKvSnapshotData(nowMs: Int64? = nil) -> Data? {
        guard let database else { return nil }
        let now = nowMs ?? Self.currentTimeMillis()
        do {
            let rows = try database.query(
                "SELECT k, v, deadline FROM kv_cache WHERE deadline = 0 OR deadline > ? ORDER BY k;",
                [.int(now)]
            ) { row -> (String, String, Int64)? in
                guard let k = row.text(0), !k.isEmpty, let v = row.text(1) else { return nil }
                return (k, v, row.int64(2))
            }.compactMap { $0 }

            guard !rows.isEmpty else { return nil }
            var out: [String: Any] = [:]
            out.reserveCapacity(rows.count + 1)
            for (k, v, deadline) in rows {
                out[k] = ["value": v, "deadline": deadline]
            }
            out[Self.snapshotMetaKey] = ["androidId": deviceIdProvider()]
            return try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        } catch {
            Logger.error("[CayStateStore] exportKvSnapshotData failed: \(error)")
            return nil
        }
    }

    /// Atomically imports a KV JSON snapshot (`cay_kv_cache.json`) into `CayStateStore.sqlite`.
    /// By default replaces all existing rows (`replaceAll: true`) to prevent stale device state from lingering.
    /// Automatically re-encrypts `userInfo_*` entries when restored onto a device with a different `androidId`.
    func importKvSnapshotData(
        _ data: Data,
        nowMs: Int64? = nil,
        replaceAll: Bool = true,
        notifyJvm: Bool = true
    ) {
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        let now = nowMs ?? Self.currentTimeMillis()
        let currentDeviceId = deviceIdProvider()
        let sourceAndroidId = (dict[Self.snapshotMetaKey] as? [String: Any])?["androidId"] as? String
        let needsLoginReencrypt = sourceAndroidId != nil && sourceAndroidId != currentDeviceId

        dbLock.lock()
        if let database {
            do {
                try database.inTransaction { db in
                    if replaceAll {
                        try db.execute("DELETE FROM kv_cache;")
                    }
                    for (key, rawEntry) in dict where !key.isEmpty && key != Self.snapshotMetaKey {
                        guard let entry = rawEntry as? [String: Any],
                              var val = entry["value"] as? String else { continue }
                        let deadline = (entry["deadline"] as? NSNumber)?.int64Value ?? 0
                        if deadline != 0 && deadline <= now { continue }

                        if needsLoginReencrypt,
                           key.hasPrefix("userInfo_"),
                           let srcId = sourceAndroidId,
                           let plaintext = Self.aesEcbDecryptBase64(val, deviceId: srcId),
                           let reencrypted = Self.aesEcbEncryptBase64(plaintext, deviceId: currentDeviceId) {
                            val = reencrypted
                        }

                        try db.execute(
                            "INSERT OR REPLACE INTO kv_cache (k, v, deadline) VALUES (?, ?, ?);",
                            [.text(key), .text(val), .int(deadline)]
                        )
                    }
                }
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] importKvSnapshotData failed: \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.removeAll()
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCachePrefix": ""])
        }
    }

    /// Exposed for unit testing hot-cache memory bounds.
    var hotCacheEntryCountForTesting: Int {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return kvCache.count
    }

    // MARK: - Cay BaseSource Typed Helpers (100% Local, ZERO JNI)

    func getLoginInfo(sourceKey: String) -> String? {
        guard !sourceKey.isEmpty,
              let encrypted = getKV(key: "userInfo_\(sourceKey)")?.value,
              !encrypted.isEmpty else { return nil }
        return Self.aesEcbDecryptBase64(encrypted, deviceId: deviceIdProvider())
    }

    func putLoginInfo(sourceKey: String, value: String?) {
        guard !sourceKey.isEmpty else { return }
        let key = "userInfo_\(sourceKey)"
        guard let value, !value.isEmpty else {
            deleteKV(key: key)
            return
        }
        if let encrypted = Self.aesEcbEncryptBase64(value, deviceId: deviceIdProvider()) {
            setKV(key: key, value: encrypted)
        }
    }

    func getLoginHeader(sourceKey: String) -> String? {
        guard !sourceKey.isEmpty else { return nil }
        return getKV(key: "loginHeader_\(sourceKey)")?.value
    }

    func putLoginHeader(sourceKey: String, value: String?) {
        guard !sourceKey.isEmpty else { return }
        let key = "loginHeader_\(sourceKey)"
        if let value, !value.isEmpty { setKV(key: key, value: value) } else { deleteKV(key: key) }
    }

    func getSourceVariable(sourceKey: String) -> String? {
        guard !sourceKey.isEmpty else { return nil }
        return getKV(key: "sourceVariable_\(sourceKey)")?.value
    }

    func putSourceVariable(sourceKey: String, value: String?) {
        guard !sourceKey.isEmpty else { return }
        let key = "sourceVariable_\(sourceKey)"
        if let value, !value.isEmpty { setKV(key: key, value: value) } else { deleteKV(key: key) }
    }

    func getSourceVariableEntry(sourceKey: String, name: String) -> String? {
        guard !sourceKey.isEmpty, !name.isEmpty else { return nil }
        return getKV(key: "v_\(sourceKey)_\(name)")?.value
    }

    func putSourceVariableEntry(sourceKey: String, name: String, value: String?) {
        guard !sourceKey.isEmpty, !name.isEmpty else { return }
        let key = "v_\(sourceKey)_\(name)"
        if let value { setKV(key: key, value: value) } else { deleteKV(key: key) }
    }

    func getExploreInfoMapJson(sourceKey: String) -> String? {
        guard !sourceKey.isEmpty else { return nil }
        return getKV(key: "infoMap_\(sourceKey)")?.value
    }

    func putExploreInfoMapJson(sourceKey: String, json: String?) {
        guard !sourceKey.isEmpty else { return }
        let key = "infoMap_\(sourceKey)"
        if let json, !json.isEmpty { setKV(key: key, value: json) } else { deleteKV(key: key) }
    }

    func hasLoginAuth(sourceKey: String) -> Bool {
        guard !sourceKey.isEmpty else { return false }
        if let hdr = getLoginHeader(sourceKey: sourceKey), !hdr.isEmpty { return true }
        if let rawUser = getKV(key: "userInfo_\(sourceKey)")?.value, !rawUser.isEmpty { return true }
        let storageDomain = CookiePersistenceService.storageDomainKey(sourceKey)
        if !storageDomain.isEmpty, let ck = getCookie(domain: storageDomain), !ck.isEmpty { return true }
        let normalized = CookiePersistenceService.normalizedDomain(sourceKey)
        if !normalized.isEmpty, normalized != storageDomain, let ck = getCookie(domain: normalized), !ck.isEmpty { return true }
        return false
    }

    /// Removes all KV state owned by a specific book source in one transaction using B-tree range scan.
    func clearSourceState(sourceKey: String, notifyJvm: Bool = true) {
        guard !sourceKey.isEmpty else { return }
        let varPrefix = "v_\(sourceKey)_"
        let exactKeys = [
            "sourceVariable_\(sourceKey)",
            "loginInfo_\(sourceKey)",
            "loginHeader_\(sourceKey)",
            "userInfo_\(sourceKey)",
            "explore_\(sourceKey)",
            "exploreKinds_\(sourceKey)",
            "infoMap_\(sourceKey)"
        ]
        dbLock.lock()
        if let database {
            do {
                try database.inTransaction { db in
                    try Self.deletePrefixRows(db: db, prefix: varPrefix)
                    for k in exactKeys {
                        try db.execute("DELETE FROM kv_cache WHERE k = ?;", [.text(k)])
                    }
                }
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] clearSourceState failed for \(sourceKey): \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.removePrefix(varPrefix)
        for k in exactKeys {
            kvCache.remove(k)
        }
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted([
                "evictCachePrefix": varPrefix,
                "evictCacheKeys": exactKeys
            ])
        }
    }

    /// Batch-removes all KV state for multiple book sources in a single SQLite transaction
    /// and a single JVM cache eviction control call.
    func clearSourceStates(sourceKeys: [String], notifyJvm: Bool = true) {
        let validKeys = sourceKeys.filter { !$0.isEmpty }
        guard !validKeys.isEmpty else { return }
        if validKeys.count == 1, let only = validKeys.first {
            clearSourceState(sourceKey: only, notifyJvm: notifyJvm)
            return
        }
        dbLock.lock()
        if let database {
            do {
                try database.inTransaction { db in
                    for sourceKey in validKeys {
                        try Self.deletePrefixRows(db: db, prefix: "v_\(sourceKey)_")
                        for prefix in ["sourceVariable_", "loginInfo_", "loginHeader_", "userInfo_", "explore_", "exploreKinds_", "infoMap_"] {
                            try db.execute("DELETE FROM kv_cache WHERE k = ?;", [.text("\(prefix)\(sourceKey)")])
                        }
                    }
                }
            } catch {
                dbLock.unlock()
                Logger.error("[CayStateStore] clearSourceStates failed for \(validKeys.count) sources: \(error)")
                return
            }
        }
        cacheLock.lock()
        kvMutationVersion &+= 1
        kvCache.removeAll()
        cacheLock.unlock()
        dbLock.unlock()
        if notifyJvm && isSharedInstance {
            CayCoreEngineRuntime.pushControlIfBooted(["evictCachePrefix": ""])
        }
    }

    // MARK: - JVM SPI JSON Dispatcher (`platformQuery("store.op", payloadJson)`)

    func handleStoreOp(payloadJson: String?) -> String? {
        guard let payloadJson,
              let data = payloadJson.data(using: .utf8),
              let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = req["op"] as? String else {
            return nil
        }

        switch op {
        case "cookie.get":
            // Strictly persistent-only: upstream CookieDao.get / CookieManager.getCookieNoSession
            // must NEVER receive in-memory session cookies or they get written back into SQLite.
            let domain = (req["domain"] as? String) ?? ""
            if let val = getCookie(domain: domain, includeSession: false) {
                return Self.encodeJson(["found": true, "value": val])
            }
            return #"{"found":false}"#

        case "cookie.set":
            let domain = (req["domain"] as? String) ?? ""
            let value = (req["value"] as? String) ?? ""
            setCookie(domain: domain, value: value, notifyJvm: false)
            return #"{"ok":true}"#

        case "cookie.setSession":
            let domain = (req["domain"] as? String) ?? ""
            let value = (req["value"] as? String) ?? ""
            setSessionCookie(domain: domain, value: value)
            return #"{"ok":true}"#

        case "cookie.deleteSession":
            let domain = (req["domain"] as? String) ?? ""
            deleteSessionCookie(domain: domain)
            return #"{"ok":true}"#

        case "cookie.delete":
            let domain = (req["domain"] as? String) ?? ""
            deleteCookie(domain: domain, notifyJvm: false)
            return #"{"ok":true}"#

        case "cookie.deleteOkHttp":
            deleteOkHttpCookies(notifyJvm: false)
            return #"{"ok":true}"#

        case "cookie.clearAll":
            clearAllCookies(notifyJvm: false)
            return #"{"ok":true}"#

        case "cookie.all":
            return Self.encodeJson(["items": allCookies()])

        case "cookie.importAll":
            let items = (req["items"] as? [String: String]) ?? [:]
            importAllCookies(items, notifyJvm: false)
            return #"{"ok":true}"#

        case "kv.get":
            let key = (req["key"] as? String) ?? ""
            let now = (req["now"] as? NSNumber)?.int64Value
            if let hit = getKV(key: key, nowMs: now) {
                return Self.encodeJson(["found": true, "value": hit.value, "deadline": hit.deadline])
            }
            return #"{"found":false}"#

        case "kv.set":
            let key = (req["key"] as? String) ?? ""
            let value = (req["value"] as? String) ?? ""
            let deadline = (req["deadline"] as? NSNumber)?.int64Value ?? 0
            setKV(key: key, value: value, deadline: deadline, notifyJvm: false)
            return #"{"ok":true}"#

        case "kv.delete":
            let key = (req["key"] as? String) ?? ""
            deleteKV(key: key, notifyJvm: false)
            return #"{"ok":true}"#

        case "kv.deletePrefix":
            let prefix = (req["prefix"] as? String) ?? ""
            deleteKVPrefix(prefix, notifyJvm: false)
            return #"{"ok":true}"#

        case "kv.clearExpired":
            let now = (req["now"] as? NSNumber)?.int64Value
            clearExpiredKV(nowMs: now)
            return #"{"ok":true}"#

        case "kv.clearSourceVariables":
            let key = (req["sourceKey"] as? String) ?? ""
            clearSourceState(sourceKey: key, notifyJvm: false)
            return #"{"ok":true}"#

        default:
            return nil
        }
    }

    // MARK: - AES-128-ECB-PKCS7 (1:1 Upstream BaseSource.putLoginInfo / getLoginInfo)

    private static func aesKeyBytes(deviceId: String) -> [UInt8] {
        var bytes = Array(deviceId.utf8.prefix(16))
        while bytes.count < 16 { bytes.append(0) }
        return bytes
    }

    private static func aesEcbEncryptBase64(_ plaintext: String, deviceId: String) -> String? {
        let key = aesKeyBytes(deviceId: deviceId)
        let input = Array(plaintext.utf8)
        var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var outLen: size_t = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES128),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key, key.count,
            nil,
            input, input.count,
            &out, out.count,
            &outLen
        )
        guard status == kCCSuccess else { return nil }
        return Data(out.prefix(outLen)).base64EncodedString()
    }

    private static func aesEcbDecryptBase64(_ base64: String, deviceId: String) -> String? {
        guard let cipher = Data(base64Encoded: base64) else { return nil }
        let key = aesKeyBytes(deviceId: deviceId)
        let input = Array(cipher)
        var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var outLen: size_t = 0
        let status = CCCrypt(
            CCOperation(kCCDecrypt),
            CCAlgorithm(kCCAlgorithmAES128),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            key, key.count,
            nil,
            input, input.count,
            &out, out.count,
            &outLen
        )
        guard status == kCCSuccess else { return nil }
        return String(bytes: out.prefix(outLen), encoding: .utf8)
    }

    // MARK: - Helpers

    private static func deletePrefixRows(db: SQLiteDatabase, prefix: String) throws {
        if let upper = SQLiteDatabase.prefixUpperBound(prefix) {
            try db.execute("DELETE FROM kv_cache WHERE k >= ? AND k < ?;", [.text(prefix), .text(upper)])
        } else {
            try db.execute("DELETE FROM kv_cache WHERE k >= ?;", [.text(prefix)])
        }
    }

    private static func currentTimeMillis() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000.0)
    }

    private static func encodeJson(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
