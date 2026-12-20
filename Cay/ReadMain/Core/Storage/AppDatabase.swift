import Foundation

/// Single authoritative SQLite WAL database for all persistent Cay / Cay business data.
///
/// Replaces scattered whole-file JSON stores (`BookSources.json`, `bookshelf.json`, `groups.json`,
/// `readtimes.json`, `pinnedbooks.json`, `pinnedexplore.json`, `bookmarks.json`, `replace_rules.json`,
/// `records.json`, `local_books_metadata.json`, `chapter_rules.json`) and oversized `UserDefaults` blobs
/// (`HttpTtsSources`, `HighlightLibrary`, `importedCustomFonts`, `BackupWebDAVConfigs`).
nonisolated final class AppDatabase: @unchecked Sendable {
    static let shared = AppDatabase()

    enum BlobKey {
        static let highlightLibrary = "highlight_library"
        static let importedCustomFonts = "custom_fonts_meta"
        static let backupWebDAVConfigs = "webdav_configs"
    }

    struct LegacyPaths: Sendable {
        let documentsDir: URL
        let appSupportDir: URL

        static var `default`: LegacyPaths {
            let fm = FileManager.default
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            return LegacyPaths(documentsDir: docs, appSupportDir: appSupport)
        }
    }

    static var defaultDatabaseURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Cay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("CayApp.sqlite")
    }

    let databaseURL: URL
    let db: SQLiteDatabase

    init(
        databaseURL: URL = AppDatabase.defaultDatabaseURL,
        legacyPaths: LegacyPaths? = .default,
        legacyDefaults: UserDefaults? = .standard
    ) {
        self.databaseURL = databaseURL
        do {
            let sqlite = try SQLiteDatabase(databaseURL: databaseURL)
            try Self.runMigrations(on: sqlite)
            self.db = sqlite
            if let legacyPaths {
                migrateLegacyDataOnce(paths: legacyPaths, defaults: legacyDefaults)
            }
        } catch {
            fatalError("[AppDatabase] Fatal SQLite initialization error at \(databaseURL.path): \(error)")
        }
    }

    func checkpoint(truncate: Bool = false) {
        db.checkpoint(truncate: truncate)
    }

    /// Enqueues an ordered background write onto `CayApp.sqlite`'s serial write queue.
    func enqueueWrite(_ operation: @escaping @Sendable (AppDatabase) -> Void) {
        db.enqueueWrite { [weak self] _ in
            guard let self else { return }
            operation(self)
        }
    }

    /// Executes an ordered write on the background serial write queue and awaits completion.
    func performWriteAsync<T: Sendable>(
        _ operation: @escaping @Sendable (AppDatabase) throws -> T
    ) async throws -> T {
        try await db.performWriteAsync { [weak self] _ in
            guard let self else {
                throw SQLiteError(code: 21, message: "AppDatabase deallocated", sql: "ASYNC_WRITE")
            }
            return try operation(self)
        }
    }

    /// Suspends until all previously enqueued background writes have committed.
    func flushPendingWrites() async {
        await db.flushPendingWrites()
    }

    /// Synchronously drains all previously enqueued background writes for read-after-write consistency.
    func flushPendingWritesSync() {
        db.flushPendingWritesSync()
    }

    /// Drains pending background writes and performs a WAL checkpoint (call off `@MainActor`).
    func flushAndCheckpoint(truncate: Bool = false) {
        db.flushPendingWritesSync()
        db.checkpoint(truncate: truncate)
    }

    // MARK: - Schema Migrations

    private static func runMigrations(on db: SQLiteDatabase) throws {
        try db.migrate(steps: [
            (version: 1, apply: { db in
                try db.exec("""
                    CREATE TABLE IF NOT EXISTS book_sources (
                        book_source_url TEXT PRIMARY KEY,
                        name TEXT NOT NULL,
                        group_name TEXT,
                        source_type INTEGER NOT NULL DEFAULT 0,
                        enabled INTEGER NOT NULL DEFAULT 1,
                        enabled_explore INTEGER NOT NULL DEFAULT 1,
                        custom_order INTEGER NOT NULL DEFAULT 0,
                        weight INTEGER NOT NULL DEFAULT 0,
                        respond_time INTEGER NOT NULL DEFAULT 180000,
                        last_update_time INTEGER NOT NULL DEFAULT 0,
                        sort_index INTEGER NOT NULL DEFAULT 0,
                        raw_json TEXT NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_book_sources_enabled
                        ON book_sources(enabled, sort_index);
                    CREATE INDEX IF NOT EXISTS idx_book_sources_group
                        ON book_sources(group_name);

                    CREATE TABLE IF NOT EXISTS books (
                        book_url TEXT NOT NULL,
                        origin TEXT NOT NULL,
                        book_id TEXT NOT NULL UNIQUE,
                        name TEXT NOT NULL,
                        author TEXT,
                        group_name TEXT,
                        dur_chapter_index INTEGER,
                        dur_chapter_pos REAL,
                        dur_chapter_title TEXT,
                        total_chapter_count INTEGER,
                        last_read_time REAL NOT NULL DEFAULT 0,
                        is_pinned INTEGER NOT NULL DEFAULT 0,
                        sort_order INTEGER NOT NULL DEFAULT 0,
                        raw_json TEXT NOT NULL,
                        PRIMARY KEY (book_url, origin)
                    );
                    CREATE INDEX IF NOT EXISTS idx_books_read_time
                        ON books(is_pinned DESC, last_read_time DESC);
                    CREATE INDEX IF NOT EXISTS idx_books_group
                        ON books(group_name);

                    CREATE TABLE IF NOT EXISTS book_groups (
                        name TEXT PRIMARY KEY,
                        sort_order INTEGER NOT NULL DEFAULT 0
                    );

                    CREATE TABLE IF NOT EXISTS pinned_explore_sources (
                        book_source_url TEXT PRIMARY KEY
                    );

                    CREATE TABLE IF NOT EXISTS bookmarks (
                        id TEXT PRIMARY KEY,
                        book_key TEXT NOT NULL,
                        book_url TEXT NOT NULL,
                        name TEXT NOT NULL,
                        chapter_index INTEGER NOT NULL,
                        chapter_pos REAL NOT NULL,
                        create_time REAL NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_bookmarks_book_key
                        ON bookmarks(book_key, create_time DESC);
                    CREATE INDEX IF NOT EXISTS idx_bookmarks_book_url
                        ON bookmarks(book_url);

                    CREATE TABLE IF NOT EXISTS reading_records (
                        book_fingerprint TEXT NOT NULL,
                        date TEXT NOT NULL,
                        book_name TEXT NOT NULL,
                        duration_seconds INTEGER NOT NULL DEFAULT 0,
                        page_count INTEGER NOT NULL DEFAULT 0,
                        chapter_count INTEGER NOT NULL DEFAULT 0,
                        estimated_char_count INTEGER NOT NULL DEFAULT 0,
                        listening_seconds INTEGER NOT NULL DEFAULT 0,
                        modified_at REAL NOT NULL,
                        PRIMARY KEY (book_fingerprint, date)
                    );
                    CREATE INDEX IF NOT EXISTS idx_reading_records_date
                        ON reading_records(date);

                    CREATE TABLE IF NOT EXISTS replace_rules (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL,
                        pattern TEXT NOT NULL,
                        replacement TEXT NOT NULL,
                        is_regex INTEGER NOT NULL DEFAULT 0,
                        is_enabled INTEGER NOT NULL DEFAULT 1,
                        scope TEXT,
                        scope_title INTEGER NOT NULL DEFAULT 0,
                        scope_content INTEGER NOT NULL DEFAULT 1,
                        exclude_scope TEXT,
                        timeout_ms INTEGER,
                        sort_order INTEGER NOT NULL DEFAULT 0,
                        group_name TEXT
                    );
                    CREATE INDEX IF NOT EXISTS idx_replace_rules_order
                        ON replace_rules(sort_order, id);

                    CREATE TABLE IF NOT EXISTS http_tts (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL UNIQUE,
                        sort_index INTEGER NOT NULL DEFAULT 0,
                        raw_json TEXT NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS local_books (
                        id TEXT PRIMARY KEY,
                        file_name TEXT NOT NULL UNIQUE,
                        file_type TEXT NOT NULL,
                        title TEXT NOT NULL,
                        added_date REAL NOT NULL,
                        last_read_time REAL,
                        is_pinned INTEGER NOT NULL DEFAULT 0,
                        group_name TEXT,
                        raw_json TEXT NOT NULL
                    );
                    CREATE INDEX IF NOT EXISTS idx_local_books_added
                        ON local_books(added_date DESC);

                    CREATE TABLE IF NOT EXISTS chapter_rules (
                        id TEXT PRIMARY KEY,
                        name TEXT NOT NULL,
                        pattern TEXT NOT NULL,
                        sort_index INTEGER NOT NULL DEFAULT 0
                    );

                    CREATE TABLE IF NOT EXISTS app_blobs (
                        k TEXT PRIMARY KEY,
                        v BLOB NOT NULL,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS app_meta (
                        k TEXT PRIMARY KEY,
                        v TEXT NOT NULL
                    );
                    """)
            })
        ])
    }

    // MARK: - Book Sources

    func fetchAllBookSources() -> [BookSource] {
        do {
            let decoder = JSONDecoder()
            return try db.query("SELECT raw_json FROM book_sources ORDER BY sort_index ASC, rowid ASC;") { row -> BookSource? in
                guard let json = row.text(0), let data = json.data(using: .utf8) else { return nil }
                return try? decoder.decode(BookSource.self, from: data)
            }.compactMap { $0 }
        } catch {
            Logger.error("[AppDatabase] fetchAllBookSources failed: \(error)")
            return []
        }
    }

    func fetchBookSource(url: String) -> BookSource? {
        guard !url.isEmpty else { return nil }
        do {
            return try db.queryOne("SELECT raw_json FROM book_sources WHERE book_source_url = ?;", [.text(url)]) { row -> BookSource? in
                guard let json = row.text(0), let data = json.data(using: .utf8) else { return nil }
                return try? JSONDecoder().decode(BookSource.self, from: data)
            } ?? nil
        } catch {
            Logger.error("[AppDatabase] fetchBookSource failed: \(error)")
            return nil
        }
    }

    func upsertBookSource(_ source: BookSource, sortIndex: Int? = nil) throws {
        let index = sortIndex ?? nextBookSourceSortIndex()
        try db.inTransaction { db in
            try Self.upsertBookSourceLocked(db: db, source: source, sortIndex: index)
        }
    }

    func upsertBookSources(_ sources: [BookSource], replaceAll: Bool = false) throws {
        try db.inTransaction { db in
            if replaceAll {
                try db.execute("DELETE FROM book_sources;")
            }
            var nextIdx = replaceAll ? 0 : Self.maxSortIndex(db: db, table: "book_sources", column: "sort_index") + 1
            for source in sources {
                let existingIdx: Int? = replaceAll ? nil : (try db.queryOne(
                    "SELECT sort_index FROM book_sources WHERE book_source_url = ?;",
                    [.text(source.id)]
                ) { $0.int(0) })
                let idx = existingIdx ?? {
                    defer { nextIdx += 1 }
                    return nextIdx
                }()
                try Self.upsertBookSourceLocked(db: db, source: source, sortIndex: idx)
            }
        }
    }

    func replaceBookSource(oldUrl: String, with source: BookSource) throws {
        try db.inTransaction { db in
            let existingIdx: Int = (try db.queryOne(
                "SELECT sort_index FROM book_sources WHERE book_source_url = ?;",
                [.text(oldUrl)]
            ) { $0.int(0) }) ?? (Self.maxSortIndex(db: db, table: "book_sources", column: "sort_index") + 1)
            if oldUrl != source.id {
                try db.execute("DELETE FROM book_sources WHERE book_source_url = ?;", [.text(oldUrl)])
            }
            try Self.upsertBookSourceLocked(db: db, source: source, sortIndex: existingIdx)
        }
    }

    func deleteBookSources(urls: [String]) throws {
        guard !urls.isEmpty else { return }
        try db.inTransaction { db in
            for url in urls where !url.isEmpty {
                try db.execute("DELETE FROM book_sources WHERE book_source_url = ?;", [.text(url)])
            }
        }
    }

    func deleteAllBookSources() throws {
        try db.execute("DELETE FROM book_sources;")
    }

    func bookSourcesPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(CAST(raw_json AS BLOB))), 0) FROM book_sources;") { $0.int64(0) }) ?? 0
    }

    private func nextBookSourceSortIndex() -> Int {
        Self.maxSortIndex(db: db, table: "book_sources", column: "sort_index") + 1
    }

    static func upsertBookSourceLocked(db: SQLiteDatabase, source: BookSource, sortIndex: Int) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(source)
        guard let rawJson = String(data: data, encoding: .utf8) else {
            throw AppError.encodingFailed(type: "BookSource")
        }
        let respondTimeValue: Int64 = source.respondTime ?? 180_000
        let lastUpdateTimeValue: Int64 = source.lastUpdateTime.flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let params: [SQLiteValue] = [
            .text(source.id),
            .text(source.name),
            .optionalText(source.group),
            .int(source.mediaType?.bookSourceType ?? 0),
            .bool(source.enabled ?? true),
            .bool(source.enabledExplore ?? true),
            .int(source.customOrder ?? 0),
            .int(source.weight ?? 0),
            .int(respondTimeValue),
            .int(lastUpdateTimeValue),
            .int(sortIndex),
            .text(rawJson)
        ]
        try db.execute(
            """
            INSERT OR REPLACE INTO book_sources (
                book_source_url, name, group_name, source_type, enabled, enabled_explore,
                custom_order, weight, respond_time, last_update_time, sort_index, raw_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            params
        )
    }

    // MARK: - Books, BookGroups & PinnedExplore

    func fetchAllBooks() -> [Book] {
        do {
            let decoder = JSONDecoder()
            return try db.query(
                """
                SELECT raw_json, group_name, dur_chapter_index, dur_chapter_pos, dur_chapter_title,
                       total_chapter_count, last_read_time, is_pinned
                FROM books
                ORDER BY sort_order ASC, rowid ASC;
                """
            ) { row -> Book? in
                guard let json = row.text(0), let data = json.data(using: .utf8),
                      var book = try? decoder.decode(Book.self, from: data) else { return nil }
                book.group = row.text(1)
                if let idx = row.optionalInt(2) { book.durChapterIndex = idx }
                if let pos = row.optionalDouble(3) { book.durChapterPos = pos }
                if let title = row.text(4) { book.durChapterTitle = title }
                if let total = row.optionalInt(5) { book.totalChapterCount = total }
                let readTs = row.double(6)
                if readTs > 0 { book.lastReadTime = Date(timeIntervalSince1970: readTs) }
                book.isPinned = row.bool(7)
                return book
            }.compactMap { $0 }
        } catch {
            Logger.error("[AppDatabase] fetchAllBooks failed: \(error)")
            return []
        }
    }

    func upsertBook(_ book: Book, sortOrder: Int? = nil) throws {
        try db.inTransaction { db in
            let order: Int
            if let sortOrder {
                order = sortOrder
            } else {
                order = (try db.queryOne(
                    "SELECT sort_order FROM books WHERE book_url = ? AND origin = ?;",
                    [.text(book.bookUrl), .text(book.bookSourceUrl ?? "")]
                ) { $0.int(0) }) ?? 0
            }
            try Self.upsertBookLocked(db: db, book: book, sortOrder: order)
        }
    }

    func replaceAllBooks(_ books: [Book]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM books;")
            for (idx, book) in books.enumerated() {
                try Self.upsertBookLocked(db: db, book: book, sortOrder: idx)
            }
        }
    }

    func updateBookLastReadTime(bookId: String, date: Date) throws {
        try db.execute(
            "UPDATE books SET last_read_time = ? WHERE book_id = ?;",
            [.double(date.timeIntervalSince1970), .text(bookId)]
        )
    }

    func updateBookPinned(bookId: String, isPinned: Bool) throws {
        try db.execute(
            "UPDATE books SET is_pinned = ? WHERE book_id = ?;",
            [.bool(isPinned), .text(bookId)]
        )
    }

    func updateBookGroup(bookId: String, groupName: String?) throws {
        try db.execute(
            "UPDATE books SET group_name = ? WHERE book_id = ?;",
            [.optionalText(groupName), .text(bookId)]
        )
    }

    func clearGroupFromBooks(groupName: String) throws {
        try db.execute(
            "UPDATE books SET group_name = NULL WHERE group_name = ?;",
            [.text(groupName)]
        )
    }

    func deleteBooks(bookIds: [String], orphanFingerprints: [String] = []) throws {
        guard !bookIds.isEmpty else { return }
        try db.inTransaction { db in
            for id in bookIds {
                try db.execute("DELETE FROM books WHERE book_id = ?;", [.text(id)])
            }
            for fp in orphanFingerprints where !fp.isEmpty {
                try db.execute("DELETE FROM bookmarks WHERE book_key = ?;", [.text(fp)])
            }
        }
    }

    func deleteBook(bookUrl: String, origin: String, orphanFingerprint: String? = nil) throws {
        try db.inTransaction { db in
            try db.execute(
                "DELETE FROM books WHERE book_url = ? AND origin = ?;",
                [.text(bookUrl), .text(origin)]
            )
            if let fp = orphanFingerprint, !fp.isEmpty {
                try db.execute("DELETE FROM bookmarks WHERE book_key = ?;", [.text(fp)])
            }
        }
    }

    func deleteAllBooksAndGroups() throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM books;")
            try db.execute("DELETE FROM book_groups;")
        }
    }

    func fetchAllBookGroups() -> [BookGroup] {
        (try? db.query("SELECT name, sort_order FROM book_groups ORDER BY sort_order ASC, rowid ASC;") { row in
            BookGroup(name: row.text(0) ?? "", order: row.int(1))
        }) ?? []
    }

    func upsertBookGroup(_ group: BookGroup, sortOrder: Int) throws {
        try db.execute(
            "INSERT OR REPLACE INTO book_groups (name, sort_order) VALUES (?, ?);",
            [.text(group.name), .int(group.order ?? sortOrder)]
        )
    }

    func deleteBookGroup(name: String) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM book_groups WHERE name = ?;", [.text(name)])
            try db.execute("UPDATE books SET group_name = NULL WHERE group_name = ?;", [.text(name)])
        }
    }

    func replaceAllBookGroups(_ groups: [BookGroup]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM book_groups;")
            for (idx, g) in groups.enumerated() {
                try db.execute(
                    "INSERT OR REPLACE INTO book_groups (name, sort_order) VALUES (?, ?);",
                    [.text(g.name), .int(g.order ?? idx)]
                )
            }
        }
    }

    func fetchPinnedExploreSources() -> Set<String> {
        let rows = (try? db.query("SELECT book_source_url FROM pinned_explore_sources;") { $0.text(0) ?? "" }) ?? []
        return Set(rows.filter { !$0.isEmpty })
    }

    func setExplorePinned(url: String, pinned: Bool) throws {
        let normalized = Self.stripLegacyZeroPrefix(url)
        guard !normalized.isEmpty else { return }
        if pinned {
            try db.execute("INSERT OR IGNORE INTO pinned_explore_sources (book_source_url) VALUES (?);", [.text(normalized)])
        } else {
            try db.execute("DELETE FROM pinned_explore_sources WHERE book_source_url = ?;", [.text(normalized)])
        }
    }

    func replacePinnedExploreSources(_ urls: Set<String>) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM pinned_explore_sources;")
            for raw in urls {
                let normalized = Self.stripLegacyZeroPrefix(raw)
                guard !normalized.isEmpty else { continue }
                try db.execute("INSERT OR IGNORE INTO pinned_explore_sources (book_source_url) VALUES (?);", [.text(normalized)])
            }
        }
    }

    func bookshelfPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(CAST(raw_json AS BLOB))), 0) FROM books;") { $0.int64(0) }) ?? 0
    }

    static func upsertBookLocked(db: SQLiteDatabase, book: Book, sortOrder: Int) throws {
        var cleanBook = book
        cleanBook.normalizeBookIdIfNeeded()
        cleanBook.infoHtml = nil
        cleanBook.tocHtml = nil
        let data = try JSONEncoder().encode(cleanBook)
        guard let rawJson = String(data: data, encoding: .utf8) else {
            throw AppError.encodingFailed(type: "Book")
        }
        // Clear any stale row owning the same book_id under a different (book_url, origin) (e.g. source change).
        try db.execute(
            "DELETE FROM books WHERE book_id = ? AND NOT (book_url = ? AND origin = ?);",
            [.text(cleanBook.bookId), .text(cleanBook.bookUrl), .text(cleanBook.id ?? "")]
        )
        try db.execute(
            """
            INSERT OR REPLACE INTO books (
                book_url, origin, book_id, name, author, group_name,
                dur_chapter_index, dur_chapter_pos, dur_chapter_title, total_chapter_count,
                last_read_time, is_pinned, sort_order, raw_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(cleanBook.bookUrl),
                .text(cleanBook.id ?? ""),
                .text(cleanBook.bookId),
                .text(cleanBook.bookname),
                .optionalText(cleanBook.author),
                .optionalText(cleanBook.group),
                .optionalInt(cleanBook.durChapterIndex),
                .optionalDouble(cleanBook.durChapterPos),
                .optionalText(cleanBook.durChapterTitle),
                .optionalInt(cleanBook.totalChapterCount),
                .double(cleanBook.lastReadTime?.timeIntervalSince1970 ?? 0),
                .bool(cleanBook.isPinned),
                .int(sortOrder),
                .text(rawJson)
            ]
        )
    }

    // MARK: - Bookmarks

    func fetchBookmarks(bookKey: String) -> [Bookmark] {
        guard !bookKey.isEmpty else { return [] }
        do {
            return try db.query(
                """
                SELECT id, book_url, name, chapter_index, chapter_pos, create_time
                FROM bookmarks
                WHERE book_key = ?
                ORDER BY create_time ASC, rowid ASC;
                """,
                [.text(bookKey)]
            ) { row in
                Bookmark(
                    id: row.text(0) ?? UUID().uuidString,
                    bookUrl: row.text(1) ?? "",
                    name: row.text(2) ?? "",
                    chapterIndex: row.int(3),
                    chapterPos: row.double(4),
                    createTime: Date(timeIntervalSince1970: row.double(5))
                )
            }
        } catch {
            Logger.error("[AppDatabase] fetchBookmarks failed: \(error)")
            return []
        }
    }

    func fetchAllBookmarksGrouped() -> [String: [Bookmark]] {
        do {
            let rows = try db.query(
                """
                SELECT book_key, id, book_url, name, chapter_index, chapter_pos, create_time
                FROM bookmarks
                ORDER BY create_time ASC, rowid ASC;
                """
            ) { row -> (String, Bookmark) in
                let key = row.text(0) ?? ""
                let bm = Bookmark(
                    id: row.text(1) ?? UUID().uuidString,
                    bookUrl: row.text(2) ?? "",
                    name: row.text(3) ?? "",
                    chapterIndex: row.int(4),
                    chapterPos: row.double(5),
                    createTime: Date(timeIntervalSince1970: row.double(6))
                )
                return (key, bm)
            }
            var grouped: [String: [Bookmark]] = [:]
            for (key, bm) in rows where !key.isEmpty {
                grouped[key, default: []].append(bm)
            }
            return grouped
        } catch {
            Logger.error("[AppDatabase] fetchAllBookmarksGrouped failed: \(error)")
            return [:]
        }
    }

    func insertBookmark(_ bookmark: Bookmark, bookKey: String) throws {
        try db.execute(
            """
            INSERT OR REPLACE INTO bookmarks (
                id, book_key, book_url, name, chapter_index, chapter_pos, create_time
            ) VALUES (?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(bookmark.id),
                .text(bookKey),
                .text(bookmark.bookUrl),
                .text(bookmark.name),
                .int(bookmark.chapterIndex),
                .double(bookmark.chapterPos),
                .double((bookmark.createTime ?? Date()).timeIntervalSince1970)
            ]
        )
    }

    func deleteBookmark(id: String) throws {
        try db.execute("DELETE FROM bookmarks WHERE id = ?;", [.text(id)])
    }

    func deleteBookmarks(bookKey: String) throws {
        try db.execute("DELETE FROM bookmarks WHERE book_key = ?;", [.text(bookKey)])
    }

    func replaceAllBookmarks(_ grouped: [String: [Bookmark]]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM bookmarks;")
            for (bookKey, list) in grouped where !bookKey.isEmpty {
                for bm in list {
                    try db.execute(
                        """
                        INSERT OR REPLACE INTO bookmarks (
                            id, book_key, book_url, name, chapter_index, chapter_pos, create_time
                        ) VALUES (?, ?, ?, ?, ?, ?, ?);
                        """,
                        [
                            .text(bm.id),
                            .text(bookKey),
                            .text(bm.bookUrl),
                            .text(bm.name),
                            .int(bm.chapterIndex),
                            .double(bm.chapterPos),
                            .double((bm.createTime ?? Date()).timeIntervalSince1970)
                        ]
                    )
                }
            }
        }
    }

    func bookmarksPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(id) + LENGTH(book_key) + LENGTH(book_url) + LENGTH(name) + 32), 0) FROM bookmarks;") { $0.int64(0) }) ?? 0
    }

    // MARK: - Reading Records

    func fetchAllReadingRecords() -> [ReadingRecord] {
        do {
            return try db.query(
                """
                SELECT book_fingerprint, book_name, date, duration_seconds, page_count,
                       chapter_count, estimated_char_count, listening_seconds, modified_at
                FROM reading_records
                ORDER BY date ASC, book_fingerprint ASC;
                """
            ) { row in
                ReadingRecord(
                    bookFingerprint: row.text(0) ?? "",
                    bookName: row.text(1) ?? "",
                    date: row.text(2) ?? "",
                    durationSeconds: row.int(3),
                    pageCount: row.int(4),
                    chapterCount: row.int(5),
                    estimatedCharCount: row.int(6),
                    listeningSeconds: row.int(7),
                    modifiedAt: Date(timeIntervalSince1970: row.double(8))
                )
            }
        } catch {
            Logger.error("[AppDatabase] fetchAllReadingRecords failed: \(error)")
            return []
        }
    }

    func incrementReadingSession(
        bookFingerprint: String,
        bookName: String,
        date: String,
        durationSeconds: Int,
        pageCount: Int,
        chapterCount: Int,
        estimatedCharCount: Int,
        modifiedAt: Date = Date()
    ) throws {
        try db.execute(
            """
            INSERT INTO reading_records (
                book_fingerprint, date, book_name, duration_seconds, page_count,
                chapter_count, estimated_char_count, listening_seconds, modified_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
            ON CONFLICT(book_fingerprint, date) DO UPDATE SET
                book_name = excluded.book_name,
                duration_seconds = duration_seconds + excluded.duration_seconds,
                page_count = page_count + excluded.page_count,
                chapter_count = chapter_count + excluded.chapter_count,
                estimated_char_count = estimated_char_count + excluded.estimated_char_count,
                modified_at = excluded.modified_at;
            """,
            [
                .text(bookFingerprint),
                .text(date),
                .text(bookName),
                .int(durationSeconds),
                .int(pageCount),
                .int(chapterCount),
                .int(estimatedCharCount),
                .double(modifiedAt.timeIntervalSince1970)
            ]
        )
    }

    func incrementListeningSession(
        bookFingerprint: String,
        bookName: String,
        date: String,
        listeningSeconds: Int,
        modifiedAt: Date = Date()
    ) throws {
        try db.execute(
            """
            INSERT INTO reading_records (
                book_fingerprint, date, book_name, duration_seconds, page_count,
                chapter_count, estimated_char_count, listening_seconds, modified_at
            ) VALUES (?, ?, ?, 0, 0, 0, 0, ?, ?)
            ON CONFLICT(book_fingerprint, date) DO UPDATE SET
                book_name = excluded.book_name,
                listening_seconds = listening_seconds + excluded.listening_seconds,
                modified_at = excluded.modified_at;
            """,
            [
                .text(bookFingerprint),
                .text(date),
                .text(bookName),
                .int(listeningSeconds),
                .double(modifiedAt.timeIntervalSince1970)
            ]
        )
    }

    func replaceAllReadingRecords(_ records: [ReadingRecord]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM reading_records;")
            for r in records {
                try db.execute(
                    """
                    INSERT OR REPLACE INTO reading_records (
                        book_fingerprint, date, book_name, duration_seconds, page_count,
                        chapter_count, estimated_char_count, listening_seconds, modified_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    [
                        .text(r.bookFingerprint),
                        .text(r.date),
                        .text(r.bookName),
                        .int(r.durationSeconds),
                        .int(r.pageCount),
                        .int(r.chapterCount),
                        .int(r.estimatedCharCount),
                        .int(r.listeningSeconds),
                        .double(r.modifiedAt.timeIntervalSince1970)
                    ]
                )
            }
        }
    }

    func deleteAllReadingRecords() throws {
        try db.execute("DELETE FROM reading_records;")
    }

    func readingRecordsPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(book_fingerprint) + LENGTH(book_name) + 64), 0) FROM reading_records;") { $0.int64(0) }) ?? 0
    }

    // MARK: - Replace Rules

    func fetchAllReplaceRules() -> [ReplaceRule] {
        do {
            return try db.query(
                """
                SELECT id, name, pattern, replacement, is_regex, is_enabled, scope,
                       scope_title, scope_content, exclude_scope, timeout_ms, sort_order, group_name
                FROM replace_rules
                ORDER BY sort_order ASC, id ASC;
                """
            ) { row in
                ReplaceRule(
                    id: row.int64(0),
                    name: row.text(1) ?? "",
                    pattern: row.text(2) ?? "",
                    replacement: row.text(3) ?? "",
                    isRegex: row.bool(4),
                    enabled: row.bool(5),
                    scope: row.text(6),
                    scopeTitle: row.bool(7),
                    scopeContent: row.bool(8),
                    excludeScope: row.text(9),
                    timeoutMillisecond: row.optionalInt(10),
                    order: row.int(11),
                    group: row.text(12)
                )
            }
        } catch {
            Logger.error("[AppDatabase] fetchAllReplaceRules failed: \(error)")
            return []
        }
    }

    func upsertReplaceRule(_ rule: ReplaceRule) throws {
        try Self.upsertReplaceRuleLocked(db: db, rule: rule)
    }

    func replaceAllReplaceRules(_ rules: [ReplaceRule]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM replace_rules;")
            for rule in rules {
                try Self.upsertReplaceRuleLocked(db: db, rule: rule)
            }
        }
    }

    func deleteReplaceRules(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try db.inTransaction { db in
            for id in ids {
                try db.execute("DELETE FROM replace_rules WHERE id = ?;", [.int(id)])
            }
        }
    }

    func deleteAllReplaceRules() throws {
        try db.execute("DELETE FROM replace_rules;")
    }

    func replaceRulesPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(name) + LENGTH(pattern) + LENGTH(replacement) + 64), 0) FROM replace_rules;") { $0.int64(0) }) ?? 0
    }

    static func upsertReplaceRuleLocked(db: SQLiteDatabase, rule: ReplaceRule) throws {
        try db.execute(
            """
            INSERT OR REPLACE INTO replace_rules (
                id, name, pattern, replacement, is_regex, is_enabled, scope,
                scope_title, scope_content, exclude_scope, timeout_ms, sort_order, group_name
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .int(rule.id),
                .text(rule.name),
                .text(rule.pattern),
                .text(rule.replacement),
                .bool(rule.isRegex ?? false),
                .bool(rule.enabled ?? true),
                .optionalText(rule.scope),
                .bool(rule.scopeTitle ?? false),
                .bool(rule.scopeContent ?? true),
                .optionalText(rule.excludeScope),
                .optionalInt(rule.timeoutMillisecond),
                .int(rule.order ?? 0),
                .optionalText(rule.group)
            ]
        )
    }

    // MARK: - HttpTTS Sources

    func fetchAllHttpTts() -> [HttpTts] {
        do {
            let decoder = JSONDecoder()
            return try db.query("SELECT raw_json FROM http_tts ORDER BY sort_index ASC, id ASC;") { row -> HttpTts? in
                guard let json = row.text(0), let data = json.data(using: .utf8) else { return nil }
                return try? decoder.decode(HttpTts.self, from: data)
            }.compactMap { $0 }
        } catch {
            Logger.error("[AppDatabase] fetchAllHttpTts failed: \(error)")
            return []
        }
    }

    func replaceAllHttpTts(_ sources: [HttpTts]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM http_tts;")
            let encoder = JSONEncoder()
            for (idx, src) in sources.enumerated() {
                let data = try encoder.encode(src)
                guard let rawJson = String(data: data, encoding: .utf8) else { continue }
                try db.execute(
                    "INSERT OR REPLACE INTO http_tts (id, name, sort_index, raw_json) VALUES (?, ?, ?, ?);",
                    [.int(src.numericId), .text(src.name), .int(idx), .text(rawJson)]
                )
            }
        }
    }

    func httpTtsPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(CAST(raw_json AS BLOB))), 0) FROM http_tts;") { $0.int64(0) }) ?? 0
    }

    // MARK: - Local Books

    func fetchAllLocalBooks() -> [LocalBook] {
        do {
            let decoder = JSONDecoder()
            return try db.query(
                """
                SELECT raw_json, last_read_time, is_pinned, group_name
                FROM local_books
                ORDER BY added_date DESC;
                """
            ) { row -> LocalBook? in
                guard let json = row.text(0), let data = json.data(using: .utf8),
                      var book = try? decoder.decode(LocalBook.self, from: data) else { return nil }
                if let ts = row.optionalDouble(1), ts > 0 {
                    book.lastReadTime = Date(timeIntervalSince1970: ts)
                }
                book.isPinned = row.bool(2)
                book.group = row.text(3)
                return book
            }.compactMap { $0 }
        } catch {
            Logger.error("[AppDatabase] fetchAllLocalBooks failed: \(error)")
            return []
        }
    }

    func upsertLocalBook(_ book: LocalBook) throws {
        try Self.upsertLocalBookLocked(db: db, book: book)
    }

    func replaceAllLocalBooks(_ books: [LocalBook]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM local_books;")
            for book in books {
                try Self.upsertLocalBookLocked(db: db, book: book)
            }
        }
    }

    func updateLocalBookPinned(id: String, isPinned: Bool) throws {
        try db.execute("UPDATE local_books SET is_pinned = ? WHERE id = ?;", [.bool(isPinned), .text(id)])
    }

    func deleteLocalBook(id: String) throws {
        try db.execute("DELETE FROM local_books WHERE id = ?;", [.text(id)])
    }

    func localBooksPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(CAST(raw_json AS BLOB))), 0) FROM local_books;") { $0.int64(0) }) ?? 0
    }

    static func upsertLocalBookLocked(db: SQLiteDatabase, book: LocalBook) throws {
        let data = try JSONEncoder().encode(book)
        guard let rawJson = String(data: data, encoding: .utf8) else {
            throw AppError.encodingFailed(type: "LocalBook")
        }
        // Clear any stale row with the same file_name under a different id (re-import replacement).
        try db.execute("DELETE FROM local_books WHERE file_name = ? AND id != ?;", [.text(book.fileName), .text(book.id)])
        try db.execute(
            """
            INSERT OR REPLACE INTO local_books (
                id, file_name, file_type, title, added_date, last_read_time, is_pinned, group_name, raw_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            [
                .text(book.id),
                .text(book.fileName),
                .text(book.fileType.rawValue),
                .text(book.title),
                .double(book.addedDate.timeIntervalSince1970),
                .optionalDouble(book.lastReadTime?.timeIntervalSince1970),
                .bool(book.isPinned),
                .optionalText(book.group),
                .text(rawJson)
            ]
        )
    }

    // MARK: - Chapter Rules

    func fetchAllChapterRules() -> [ChapterRule] {
        (try? db.query("SELECT id, name, pattern FROM chapter_rules ORDER BY sort_index ASC, rowid ASC;") { row in
            ChapterRule(
                id: UUID(uuidString: row.text(0) ?? "") ?? UUID(),
                name: row.text(1) ?? "",
                pattern: row.text(2) ?? ""
            )
        }) ?? []
    }

    func replaceAllChapterRules(_ rules: [ChapterRule]) throws {
        try db.inTransaction { db in
            try db.execute("DELETE FROM chapter_rules;")
            for (idx, rule) in rules.enumerated() {
                try db.execute(
                    "INSERT OR REPLACE INTO chapter_rules (id, name, pattern, sort_index) VALUES (?, ?, ?, ?);",
                    [.text(rule.id.uuidString), .text(rule.name), .text(rule.pattern), .int(idx)]
                )
            }
        }
    }

    func chapterRulesPayloadByteSize() -> Int64 {
        (try? db.queryOne("SELECT COALESCE(SUM(LENGTH(id) + LENGTH(name) + LENGTH(pattern)), 0) FROM chapter_rules;") { $0.int64(0) }) ?? 0
    }

    // MARK: - App Blobs (replaces oversized UserDefaults JSON payloads)

    func getBlob(key: String) -> Data? {
        guard !key.isEmpty else { return nil }
        return (try? db.queryOne("SELECT v FROM app_blobs WHERE k = ?;", [.text(key)]) { $0.blob(0) }) ?? nil
    }

    func setBlob(key: String, data: Data) throws {
        guard !key.isEmpty else { return }
        try db.execute(
            "INSERT OR REPLACE INTO app_blobs (k, v, updated_at) VALUES (?, ?, ?);",
            [.text(key), .blob(data), .double(Date().timeIntervalSince1970)]
        )
    }

    func deleteBlob(key: String) throws {
        guard !key.isEmpty else { return }
        try db.execute("DELETE FROM app_blobs WHERE k = ?;", [.text(key)])
    }

    func blobByteSize(key: String) -> Int64 {
        (try? db.queryOne("SELECT COALESCE(LENGTH(v), 0) FROM app_blobs WHERE k = ?;", [.text(key)]) { $0.int64(0) }) ?? 0
    }

    // MARK: - Meta & Helpers

    func getMeta(_ key: String) -> String? {
        (try? db.queryOne("SELECT v FROM app_meta WHERE k = ?;", [.text(key)]) { $0.text(0) }) ?? nil
    }

    func setMeta(_ key: String, value: String) throws {
        try db.execute("INSERT OR REPLACE INTO app_meta (k, v) VALUES (?, ?);", [.text(key), .text(value)])
    }

    static func stripLegacyZeroPrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("0_") {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    private static func maxSortIndex(db: SQLiteDatabase, table: String, column: String) -> Int {
        (try? db.queryOne("SELECT COALESCE(MAX(\(column)), -1) FROM \(table);") { $0.int(0) }) ?? -1
    }
}
