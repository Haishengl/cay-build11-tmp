import Foundation
import SQLite3

/// Typed SQLite3 error preserving exact SQLite return code, message, and statement context.
nonisolated struct SQLiteError: Error, LocalizedError, Sendable {
    let code: Int32
    let message: String
    let sql: String

    var errorDescription: String? {
        "SQLiteError(\(code)): \(message) [\(sql)]"
    }
}

/// Bindable parameter value preserving exact UTF-8 bytes (including embedded NULs) and raw BLOBs.
nonisolated enum SQLiteValue: Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    static func int(_ value: Int) -> SQLiteValue { .int(Int64(value)) }
    static func bool(_ value: Bool) -> SQLiteValue { .int(value ? 1 : 0) }
    static func optionalText(_ value: String?) -> SQLiteValue {
        if let value { return .text(value) }
        return .null
    }
    static func optionalInt(_ value: Int?) -> SQLiteValue {
        if let value { return .int(Int64(value)) }
        return .null
    }
    static func optionalDouble(_ value: Double?) -> SQLiteValue {
        if let value { return .double(value) }
        return .null
    }
    static func optionalBlob(_ value: Data?) -> SQLiteValue {
        if let value { return .blob(value) }
        return .null
    }
}

/// Zero-copy row accessor valid only during a `query` / `queryOne` callback.
/// Uses `sqlite3_column_bytes` for exact UTF-8 byte lengths so embedded `\0` bytes never truncate.
nonisolated struct SQLiteRow {
    fileprivate let stmt: OpaquePointer

    func isNull(_ index: Int32) -> Bool {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
    }

    func int64(_ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    func optionalInt64(_ index: Int32) -> Int64? {
        isNull(index) ? nil : sqlite3_column_int64(stmt, index)
    }

    func int(_ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    func optionalInt(_ index: Int32) -> Int? {
        isNull(index) ? nil : Int(sqlite3_column_int64(stmt, index))
    }

    func bool(_ index: Int32) -> Bool {
        sqlite3_column_int64(stmt, index) != 0
    }

    func double(_ index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    func optionalDouble(_ index: Int32) -> Double? {
        isNull(index) ? nil : sqlite3_column_double(stmt, index)
    }

    func text(_ index: Int32) -> String? {
        guard !isNull(index) else { return nil }
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        if byteCount <= 0 { return "" }
        let buffer = UnsafeBufferPointer(start: ptr, count: byteCount)
        return String(decoding: buffer, as: UTF8.self)
    }

    func blob(_ index: Int32) -> Data? {
        guard !isNull(index) else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        guard byteCount > 0, let ptr = sqlite3_column_blob(stmt, index) else { return Data() }
        return Data(bytes: ptr, count: byteCount)
    }
}

/// Shared zero-dependency native SQLite3 WAL engine with true WAL read/write connection separation.
///
/// Concurrency Architecture:
/// - **Write connection (`writeDB`)** guarded by `writeLock` (`NSRecursiveLock`): handles all DML/DDL,
///   transactions, schema migrations, and WAL checkpoints.
/// - **Read-only connection (`readDB`)** guarded by `readLock` (`NSRecursiveLock`), opened with
///   `SQLITE_OPEN_READONLY` + `PRAGMA query_only = ON`: serves concurrent `query` / `queryOne` snapshots
///   without contending on `writeLock` while background writes/migrations/checkpoints run.
/// - **Read-your-own-writes inside transactions**: `writeTransactionOwner` tracks the exact OS thread
///   holding an active write transaction; queries on that thread route to `writeDB`, while queries on
///   all other threads use `readDB`.
/// - **Strict lock ordering**: `close()` / corruption rebuild always acquires `writeLock -> readLock`.
///   Read operations acquire only `readLock`, guaranteeing deadlock freedom.
/// - **Ordered serial persistence queue (`writeQueue`)**: allows `@MainActor` services to offload
///   writes strictly in FIFO order and synchronize via `flushPendingWrites()`.
nonisolated final class SQLiteDatabase: @unchecked Sendable {
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let databaseURL: URL
    private let writeLock = NSRecursiveLock()
    private let readLock = NSRecursiveLock()
    private let writeTransactionOwner = LockedState<ObjectIdentifier?>(nil)
    private let writeQueue: DispatchQueue
    private let writeQueueKey = DispatchSpecificKey<UInt8>()

    private var writeDB: OpaquePointer?
    private var readDB: OpaquePointer?
    private var writeStmtCache: [String: OpaquePointer] = [:]
    private var readStmtCache: [String: OpaquePointer] = [:]
    private var inUseWriteSQL: Set<String> = []
    private var inUseReadSQL: Set<String> = []
    private var transactionDepth: Int = 0
    private(set) var recoveredFromCorruption: Bool = false

    init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        self.writeQueue = DispatchQueue(
            label: "com.cay.sqlite.write.\(databaseURL.lastPathComponent)",
            qos: .utility
        )
        self.writeQueue.setSpecific(key: writeQueueKey, value: 1)
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try openAndVerifyLocked()
    }

    deinit {
        close()
    }

    func close() {
        writeLock.lock()
        defer { writeLock.unlock() }
        readLock.lock()
        defer { readLock.unlock() }
        closeLocked()
    }

    // MARK: - Ordered Async Write Channel

    /// Enqueues a background write operation strictly in FIFO order on this database's serial write queue.
    func enqueueWrite(_ operation: @escaping @Sendable (SQLiteDatabase) -> Void) {
        writeQueue.async { [weak self] in
            guard let self else { return }
            autoreleasepool {
                operation(self)
            }
        }
    }

    /// Executes a write operation on this database's serial write queue and awaits its result.
    func performWriteAsync<T: Sendable>(
        _ operation: @escaping @Sendable (SQLiteDatabase) throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SQLiteError(code: SQLITE_MISUSE, message: "Database deallocated", sql: "ASYNC_WRITE"))
                    return
                }
                autoreleasepool {
                    do {
                        let value = try operation(self)
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// Suspends until all previously enqueued `enqueueWrite` operations have finished committing.
    func flushPendingWrites() async {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume()
            }
        }
    }

    private var isOnWriteQueue: Bool {
        DispatchQueue.getSpecific(key: writeQueueKey) != nil
    }

    /// Executes a synchronous write strictly serialized on `writeQueue` (reentrant-safe if already
    /// executing inside `writeQueue`). Guarantees zero out-of-order interleaving with `enqueueWrite`.
    @discardableResult
    func performWriteSync<T>(_ operation: (SQLiteDatabase) throws -> T) throws -> T {
        if isOnWriteQueue {
            return try autoreleasepool {
                try operation(self)
            }
        }
        return try writeQueue.sync {
            try autoreleasepool {
                try operation(self)
            }
        }
    }

    /// Synchronously drains all previously enqueued writes (must only be called off `@MainActor`,
    /// e.g. from `BlockingIOExecutor` before checkpointing).
    func flushPendingWritesSync() {
        guard !isOnWriteQueue else { return }
        writeQueue.sync {}
    }

    // MARK: - Open & Corruption Recovery

    private func closeLocked() {
        for stmt in readStmtCache.values {
            sqlite3_finalize(stmt)
        }
        readStmtCache.removeAll(keepingCapacity: false)
        if let readDB {
            sqlite3_close_v2(readDB)
            self.readDB = nil
        }

        for stmt in writeStmtCache.values {
            sqlite3_finalize(stmt)
        }
        writeStmtCache.removeAll(keepingCapacity: false)
        if let writeDB {
            sqlite3_close_v2(writeDB)
            self.writeDB = nil
        }
        transactionDepth = 0
        writeTransactionOwner.value = nil
    }

    private func openAndVerifyLocked() throws {
        do {
            try openConnectionsLocked()
            try verifyIntegrityLocked()
        } catch let err as SQLiteError where Self.isCorruptionError(err.code) {
            Logger.error("[SQLiteDatabase] Corrupt DB detected at \(databaseURL.lastPathComponent) (\(err.message)); quarantining and rebuilding.")
            closeLocked()
            quarantineCorruptFilesLocked()
            recoveredFromCorruption = true
            try openConnectionsLocked()
            try verifyIntegrityLocked()
        }
    }

    private func openConnectionsLocked() throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let openCode = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard openCode == SQLITE_OK, let handle else {
            let msg = handle.flatMap { sqlite3_errmsg($0).map { String(cString: $0) } } ?? "sqlite3_open_v2 failed"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteError(code: openCode, message: msg, sql: "OPEN \(databaseURL.lastPathComponent)")
        }
        self.writeDB = handle

        try execRawLocked(handle, "PRAGMA journal_mode = WAL;")
        try execRawLocked(handle, "PRAGMA synchronous = NORMAL;")
        try execRawLocked(handle, "PRAGMA busy_timeout = 5000;")
        try execRawLocked(handle, "PRAGMA foreign_keys = ON;")
        try execRawLocked(handle, "PRAGMA temp_store = MEMORY;")

        // Open independent read-only WAL connection so reads never stall behind writeLock.
        var roHandle: OpaquePointer?
        let roFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let roCode = sqlite3_open_v2(databaseURL.path, &roHandle, roFlags, nil)
        if roCode == SQLITE_OK, let roHandle {
            self.readDB = roHandle
            try? execRawLocked(roHandle, "PRAGMA query_only = ON;")
            try? execRawLocked(roHandle, "PRAGMA busy_timeout = 5000;")
            try? execRawLocked(roHandle, "PRAGMA temp_store = MEMORY;")
        } else if let roHandle {
            sqlite3_close_v2(roHandle)
        }
    }

    private func verifyIntegrityLocked() throws {
        let status = (try queryOneOnWriteLocked("PRAGMA quick_check(1);") { $0.text(0) }) ?? nil
        guard status?.lowercased() == "ok" else {
            throw SQLiteError(
                code: SQLITE_CORRUPT,
                message: "quick_check failed: \(status ?? "nil")",
                sql: "PRAGMA quick_check(1);"
            )
        }
    }

    private func quarantineCorruptFilesLocked() {
        let fm = FileManager.default
        let ts = Int64(Date().timeIntervalSince1970)
        let basePath = databaseURL.path
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: basePath + suffix)
            guard fm.fileExists(atPath: src.path) else { continue }
            let dst = URL(fileURLWithPath: "\(basePath).corrupt.\(ts)\(suffix)")
            try? fm.removeItem(at: dst)
            try? fm.moveItem(at: src, to: dst)
        }
    }

    private static func isCorruptionError(_ code: Int32) -> Bool {
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB || primary == SQLITE_FORMAT
    }

    private func isCurrentThreadInWriteTransaction() -> Bool {
        writeTransactionOwner.value == ObjectIdentifier(Thread.current)
    }

    // MARK: - Transactions & Schema Migrations

    @discardableResult
    func inTransaction<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        try performWriteSync { db in
            try db.inTransactionOnWriteQueue(body)
        }
    }

    private func inTransactionOnWriteQueue<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let writeDB else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: "BEGIN")
        }

        let isNested = transactionDepth > 0
        let savepointName = "sp_\(transactionDepth)"
        if isNested {
            try execRawLocked(writeDB, "SAVEPOINT \(savepointName);")
        } else {
            try execRawLocked(writeDB, "BEGIN IMMEDIATE TRANSACTION;")
            writeTransactionOwner.value = ObjectIdentifier(Thread.current)
        }
        transactionDepth += 1
        defer {
            transactionDepth -= 1
            if !isNested {
                writeTransactionOwner.value = nil
            }
        }

        do {
            let result = try body(self)
            if isNested {
                try execRawLocked(writeDB, "RELEASE SAVEPOINT \(savepointName);")
            } else {
                try execRawLocked(writeDB, "COMMIT;")
            }
            return result
        } catch {
            if isNested {
                try? execRawLocked(writeDB, "ROLLBACK TO SAVEPOINT \(savepointName);")
                try? execRawLocked(writeDB, "RELEASE SAVEPOINT \(savepointName);")
            } else {
                try? execRawLocked(writeDB, "ROLLBACK;")
            }
            throw error
        }
    }

    var userVersion: Int {
        get {
            writeLock.lock()
            defer { writeLock.unlock() }
            return (try? queryOneOnWriteLocked("PRAGMA user_version;") { $0.int(0) }) ?? 0
        }
        set {
            _ = try? performWriteSync { db in
                db.writeLock.lock()
                defer { db.writeLock.unlock() }
                guard let writeDB = db.writeDB else { return }
                try? db.execRawLocked(writeDB, "PRAGMA user_version = \(newValue);")
            }
        }
    }

    func migrate(steps: [(version: Int, apply: (SQLiteDatabase) throws -> Void)]) throws {
        try performWriteSync { db in
            db.writeLock.lock()
            defer { db.writeLock.unlock() }
            let sorted = steps.sorted { $0.version < $1.version }
            var current = db.userVersion
            for step in sorted where step.version > current {
                try db.inTransactionOnWriteQueue { database in
                    try step.apply(database)
                    guard let handle = database.writeDB else { return }
                    try database.execRawLocked(handle, "PRAGMA user_version = \(step.version);")
                }
                current = step.version
            }
        }
    }

    // MARK: - Execution & Querying

    func exec(_ sql: String) throws {
        try performWriteSync { db in
            db.writeLock.lock()
            defer { db.writeLock.unlock() }
            guard let writeDB = db.writeDB else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: sql)
            }
            try db.execRawLocked(writeDB, sql)
        }
    }

    @discardableResult
    func execute(_ sql: String, _ params: [SQLiteValue] = []) throws -> Int {
        try performWriteSync { db in
            db.writeLock.lock()
            defer { db.writeLock.unlock() }
            guard let writeDB = db.writeDB else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: sql)
            }
            let (stmt, isTemporary) = try db.checkoutStatementLocked(
                db: writeDB,
                cache: &db.writeStmtCache,
                inUse: &db.inUseWriteSQL,
                sql: sql
            )
            defer {
                db.checkinStatementLocked(stmt: stmt, isTemporary: isTemporary, inUse: &db.inUseWriteSQL, sql: sql)
            }
            try db.bindLocked(stmt: stmt, params: params, db: writeDB, sql: sql)
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
                throw db.lastErrorLocked(db: writeDB, code: rc, sql: sql)
            }
            return Int(sqlite3_changes(writeDB))
        }
    }

    func query<T>(_ sql: String, _ params: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> [T] {
        if isCurrentThreadInWriteTransaction() {
            writeLock.lock()
            defer { writeLock.unlock() }
            guard let writeDB else {
                throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: sql)
            }
            return try queryLocked(db: writeDB, cache: &writeStmtCache, inUse: &inUseWriteSQL, sql: sql, params: params, map: map)
        }

        readLock.lock()
        defer { readLock.unlock() }
        if let readDB {
            return try queryLocked(db: readDB, cache: &readStmtCache, inUse: &inUseReadSQL, sql: sql, params: params, map: map)
        }

        // Fallback if readDB was unavailable (acquire writeLock after releasing readLock to preserve lock ordering).
        readLock.unlock()
        writeLock.lock()
        defer {
            writeLock.unlock()
            readLock.lock()
        }
        guard let writeDB else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: sql)
        }
        return try queryLocked(db: writeDB, cache: &writeStmtCache, inUse: &inUseWriteSQL, sql: sql, params: params, map: map)
    }

    func queryOne<T>(_ sql: String, _ params: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> T? {
        if isCurrentThreadInWriteTransaction() {
            writeLock.lock()
            defer { writeLock.unlock() }
            return try queryOneOnWriteLocked(sql, params, map: map)
        }

        readLock.lock()
        defer { readLock.unlock() }
        if let readDB {
            return try queryOneLocked(db: readDB, cache: &readStmtCache, inUse: &inUseReadSQL, sql: sql, params: params, map: map)
        }

        readLock.unlock()
        writeLock.lock()
        defer {
            writeLock.unlock()
            readLock.lock()
        }
        return try queryOneOnWriteLocked(sql, params, map: map)
    }

    @discardableResult
    func checkpoint(truncate: Bool = false) -> (rc: Int32, logFrames: Int32, checkpointedFrames: Int32) {
        (try? performWriteSync { db in
            db.writeLock.lock()
            defer { db.writeLock.unlock() }
            guard let writeDB = db.writeDB else { return (SQLITE_MISUSE, 0, 0) }
            let mode = truncate ? SQLITE_CHECKPOINT_TRUNCATE : SQLITE_CHECKPOINT_PASSIVE
            var logFrames: Int32 = 0
            var checkpointedFrames: Int32 = 0
            let rc = sqlite3_wal_checkpoint_v2(writeDB, nil, mode, &logFrames, &checkpointedFrames)
            if rc != SQLITE_OK {
                Logger.debug("[SQLiteDatabase] WAL checkpoint(\(truncate ? "TRUNCATE" : "PASSIVE")) rc=\(rc) log=\(logFrames) done=\(checkpointedFrames) for \(db.databaseURL.lastPathComponent)")
            }
            return (rc, logFrames, checkpointedFrames)
        }) ?? (SQLITE_ERROR, 0, 0)
    }

    func vacuum() throws {
        try performWriteSync { db in
            db.writeLock.lock()
            defer { db.writeLock.unlock() }
            guard let writeDB = db.writeDB else { return }
            try db.execRawLocked(writeDB, "VACUUM;")
        }
    }

    /// Computes an exact B-tree upper bound string for SQLite `BINARY` UTF-8 prefix range queries (`k >= prefix AND k < upper`).
    /// Because UTF-8 preserves Unicode scalar lexicographical ordering, incrementing the last scalar `< 0x10FFFF`
    /// (skipping UTF-16 surrogates) produces the tightest valid UTF-8 exclusive upper bound.
    static func prefixUpperBound(_ prefix: String) -> String? {
        guard !prefix.isEmpty else { return nil }
        var scalars = Array(prefix.unicodeScalars)
        while let last = scalars.popLast() {
            var nextValue = last.value &+ 1
            if nextValue >= 0xD800 && nextValue <= 0xDFFF {
                nextValue = 0xE000
            }
            if nextValue <= 0x10FFFF, let nextScalar = UnicodeScalar(nextValue) {
                scalars.append(nextScalar)
                return String(String.UnicodeScalarView(scalars))
            }
        }
        return nil
    }

    // MARK: - Internal Locked Helpers

    private func queryLocked<T>(
        db: OpaquePointer,
        cache: inout [String: OpaquePointer],
        inUse: inout Set<String>,
        sql: String,
        params: [SQLiteValue],
        map: (SQLiteRow) throws -> T
    ) throws -> [T] {
        let (stmt, isTemporary) = try checkoutStatementLocked(db: db, cache: &cache, inUse: &inUse, sql: sql)
        defer {
            checkinStatementLocked(stmt: stmt, isTemporary: isTemporary, inUse: &inUse, sql: sql)
        }
        try bindLocked(stmt: stmt, params: params, db: db, sql: sql)
        var rows: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                rows.append(try map(SQLiteRow(stmt: stmt)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw lastErrorLocked(db: db, code: rc, sql: sql)
            }
        }
        return rows
    }

    private func queryOneOnWriteLocked<T>(
        _ sql: String,
        _ params: [SQLiteValue] = [],
        map: (SQLiteRow) throws -> T
    ) throws -> T? {
        guard let writeDB else {
            throw SQLiteError(code: SQLITE_MISUSE, message: "Database is closed", sql: sql)
        }
        return try queryOneLocked(db: writeDB, cache: &writeStmtCache, inUse: &inUseWriteSQL, sql: sql, params: params, map: map)
    }

    private func queryOneLocked<T>(
        db: OpaquePointer,
        cache: inout [String: OpaquePointer],
        inUse: inout Set<String>,
        sql: String,
        params: [SQLiteValue],
        map: (SQLiteRow) throws -> T
    ) throws -> T? {
        let (stmt, isTemporary) = try checkoutStatementLocked(db: db, cache: &cache, inUse: &inUse, sql: sql)
        defer {
            checkinStatementLocked(stmt: stmt, isTemporary: isTemporary, inUse: &inUse, sql: sql)
        }
        try bindLocked(stmt: stmt, params: params, db: db, sql: sql)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return try map(SQLiteRow(stmt: stmt))
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw lastErrorLocked(db: db, code: rc, sql: sql)
        }
    }

    private func checkoutStatementLocked(
        db: OpaquePointer,
        cache: inout [String: OpaquePointer],
        inUse: inout Set<String>,
        sql: String
    ) throws -> (stmt: OpaquePointer, isTemporary: Bool) {
        if inUse.contains(sql) {
            var tempStmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, sql, -1, &tempStmt, nil)
            guard rc == SQLITE_OK, let tempStmt else {
                throw lastErrorLocked(db: db, code: rc, sql: sql)
            }
            return (tempStmt, true)
        }
        if let cached = cache[sql] {
            inUse.insert(sql)
            return (cached, false)
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw lastErrorLocked(db: db, code: rc, sql: sql)
        }
        cache[sql] = stmt
        inUse.insert(sql)
        return (stmt, false)
    }

    private func checkinStatementLocked(
        stmt: OpaquePointer,
        isTemporary: Bool,
        inUse: inout Set<String>,
        sql: String
    ) {
        if isTemporary {
            sqlite3_finalize(stmt)
        } else {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            inUse.remove(sql)
        }
    }

    private func bindLocked(stmt: OpaquePointer, params: [SQLiteValue], db: OpaquePointer, sql: String) throws {
        for (offset, param) in params.enumerated() {
            let idx = Int32(offset + 1)
            let rc: Int32
            switch param {
            case .null:
                rc = sqlite3_bind_null(stmt, idx)
            case .int(let v):
                rc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v):
                rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let s):
                let bytes = Array(s.utf8)
                if bytes.isEmpty {
                    rc = sqlite3_bind_text(stmt, idx, "", 0, Self.transientDestructor)
                } else {
                    rc = bytes.withUnsafeBufferPointer { ptr in
                        sqlite3_bind_text(
                            stmt,
                            idx,
                            UnsafeRawPointer(ptr.baseAddress)?.assumingMemoryBound(to: CChar.self),
                            Int32(ptr.count),
                            Self.transientDestructor
                        )
                    }
                }
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(stmt, idx, 0)
                } else {
                    rc = data.withUnsafeBytes { raw in
                        sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(raw.count), Self.transientDestructor)
                    }
                }
            }
            guard rc == SQLITE_OK else {
                throw lastErrorLocked(db: db, code: rc, sql: sql)
            }
        }
    }

    private func execRawLocked(_ handle: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) }
                ?? sqlite3_errmsg(handle).map { String(cString: $0) }
                ?? "sqlite3_exec failed"
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteError(code: rc, message: message, sql: sql)
        }
    }

    private func lastErrorLocked(db: OpaquePointer, code: Int32, sql: String) -> SQLiteError {
        let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "SQLite failure"
        return SQLiteError(code: code, message: message, sql: sql)
    }
}
