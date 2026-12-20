import CryptoKit
import Foundation

/// High-speed rebuildable SQLite WAL cache located in `Caches/ChapterCache/ChapterCache.sqlite`.
///
/// Consolidates:
/// 1. Network book chapter lists, lightweight summaries, chapter verbatim text & `readerAccessURL`
///    (eliminates thousands of small `chapter_N.txt` / `metadata_N.json` / `chapter_summary.json` files
///    and full-directory startup scans).
/// 2. Local book parsed chapter indices & EPUB unpacked chapter bodies
///    (eliminates `Documents/Books/_meta/*_chapters.json` and `*_epub_bodies.json`).
nonisolated final class ChapterCacheDatabase: @unchecked Sendable {
    static let shared = ChapterCacheDatabase()

    static var defaultCacheDirectoryURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("ChapterCache", isDirectory: true)
    }

    static var defaultDatabaseURL: URL {
        defaultCacheDirectoryURL.appendingPathComponent("ChapterCache.sqlite")
    }

    let databaseURL: URL
    let db: SQLiteDatabase

    init(databaseURL: URL = ChapterCacheDatabase.defaultDatabaseURL) {
        self.databaseURL = databaseURL
        do {
            let sqlite = try SQLiteDatabase(databaseURL: databaseURL)
            try Self.runMigrations(on: sqlite)
            self.db = sqlite
        } catch {
            fatalError("[ChapterCacheDatabase] Fatal SQLite initialization error at \(databaseURL.path): \(error)")
        }
    }

    /// Enqueues an ordered background write onto `ChapterCache.sqlite`'s serial write queue.
    func enqueueWrite(_ operation: @escaping @Sendable (ChapterCacheDatabase) -> Void) {
        db.enqueueWrite { [weak self] _ in
            guard let self else { return }
            operation(self)
        }
    }

    /// Suspends until all previously enqueued background cache writes have committed.
    func flushPendingWrites() async {
        await db.flushPendingWrites()
    }

    /// Drains pending writes and checkpoints WAL (call off `@MainActor`).
    func flushAndCheckpoint(truncate: Bool = false) {
        db.flushPendingWritesSync()
        db.checkpoint(truncate: truncate)
    }

    private static func runMigrations(on db: SQLiteDatabase) throws {
        try db.migrate(steps: [
            (version: 1, apply: { db in
                try db.exec("""
                    CREATE TABLE IF NOT EXISTS cached_books (
                        cache_key TEXT PRIMARY KEY,
                        chapter_count INTEGER NOT NULL DEFAULT 0,
                        last_chapter_name TEXT,
                        chapters_json TEXT NOT NULL,
                        byte_size INTEGER NOT NULL DEFAULT 0,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS cached_chapters (
                        cache_key TEXT NOT NULL,
                        chapter_index INTEGER NOT NULL,
                        content TEXT NOT NULL,
                        reader_access_url TEXT,
                        byte_size INTEGER NOT NULL DEFAULT 0,
                        updated_at REAL NOT NULL,
                        PRIMARY KEY (cache_key, chapter_index)
                    );
                    CREATE INDEX IF NOT EXISTS idx_cached_chapters_key
                        ON cached_chapters(cache_key);

                    CREATE TABLE IF NOT EXISTS local_book_chapters (
                        book_id TEXT PRIMARY KEY,
                        chapters_json TEXT NOT NULL,
                        byte_size INTEGER NOT NULL DEFAULT 0,
                        updated_at REAL NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS local_epub_bodies (
                        book_id TEXT NOT NULL,
                        chapter_index INTEGER NOT NULL,
                        content TEXT NOT NULL,
                        byte_size INTEGER NOT NULL DEFAULT 0,
                        PRIMARY KEY (book_id, chapter_index)
                    );
                    CREATE INDEX IF NOT EXISTS idx_local_epub_bodies_book
                        ON local_epub_bodies(book_id);

                    CREATE TABLE IF NOT EXISTS cache_meta (
                        k TEXT PRIMARY KEY,
                        v TEXT NOT NULL
                    );
                    """)
            })
        ])
    }

    // MARK: - Network Book Chapters & Summaries

    func loadAllSummariesAndIndices() -> (
        summaries: [String: (count: Int, lastChapterName: String?)],
        indices: [String: Set<Int>]
    ) {
        var summaries: [String: (count: Int, lastChapterName: String?)] = [:]
        var indices: [String: Set<Int>] = [:]
        do {
            let bookRows = try db.query("SELECT cache_key, chapter_count, last_chapter_name FROM cached_books;") { row in
                (row.text(0) ?? "", row.int(1), row.text(2))
            }
            for (key, count, lastName) in bookRows where !key.isEmpty {
                summaries[key] = (count: count, lastChapterName: lastName)
            }
            let chRows = try db.query("SELECT cache_key, chapter_index FROM cached_chapters;") { row in
                (row.text(0) ?? "", row.int(1))
            }
            for (key, idx) in chRows where !key.isEmpty {
                indices[key, default: []].insert(idx)
            }
        } catch {
            Logger.error("[ChapterCacheDatabase] loadAllSummariesAndIndices failed: \(error)")
        }
        return (summaries, indices)
    }

    func getChapterList(cacheKey: String) -> [Chapter]? {
        guard !cacheKey.isEmpty else { return nil }
        do {
            guard let json = try db.queryOne(
                "SELECT chapters_json FROM cached_books WHERE cache_key = ?;",
                [.text(cacheKey)],
                map: { $0.text(0) }
            ) ?? nil,
                  let data = json.data(using: .utf8) else {
                return nil
            }
            return try JSONDecoder().decode([Chapter].self, from: data)
        } catch {
            Logger.debug("[ChapterCacheDatabase] getChapterList failed: \(error)")
            return nil
        }
    }

    func saveChapterList(cacheKey: String, chapters: [Chapter]) {
        guard !cacheKey.isEmpty else { return }
        do {
            let data = try JSONEncoder().encode(chapters)
            guard let json = String(data: data, encoding: .utf8) else { return }
            try db.execute(
                """
                INSERT OR REPLACE INTO cached_books (
                    cache_key, chapter_count, last_chapter_name, chapters_json, byte_size, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?);
                """,
                [
                    .text(cacheKey),
                    .int(chapters.count),
                    .optionalText(chapters.last?.name),
                    .text(json),
                    .int(data.count),
                    .double(Date().timeIntervalSince1970)
                ]
            )
        } catch {
            Logger.debug("[ChapterCacheDatabase] saveChapterList failed: \(error)")
        }
    }

    func hasChapterList(cacheKey: String) -> Bool {
        guard !cacheKey.isEmpty else { return false }
        let hit = (try? db.queryOne("SELECT 1 FROM cached_books WHERE cache_key = ?;", [.text(cacheKey)]) { $0.int(0) }) ?? nil
        return hit != nil
    }

    func getChapterSummary(cacheKey: String) -> (count: Int, lastChapterName: String?)? {
        guard !cacheKey.isEmpty else { return nil }
        return (try? db.queryOne(
            "SELECT chapter_count, last_chapter_name FROM cached_books WHERE cache_key = ?;",
            [.text(cacheKey)]
        ) { (count: $0.int(0), lastChapterName: $0.text(1)) }) ?? nil
    }

    func getChapterPayload(cacheKey: String, chapterIndex: Int) -> (content: String, readerAccessURL: String?)? {
        guard !cacheKey.isEmpty else { return nil }
        do {
            return try db.queryOne(
                "SELECT content, reader_access_url FROM cached_chapters WHERE cache_key = ? AND chapter_index = ?;",
                [.text(cacheKey), .int(chapterIndex)]
            ) { row -> (String, String?)? in
                guard let content = row.text(0), !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                let url = row.text(1)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (content, url?.isEmpty == false ? url : nil)
            } ?? nil
        } catch {
            Logger.debug("[ChapterCacheDatabase] getChapterPayload failed: \(error)")
            return nil
        }
    }

    func saveChapterPayload(cacheKey: String, chapterIndex: Int, content: String, readerAccessURL: String?) {
        guard !cacheKey.isEmpty, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let trimmedURL = readerAccessURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveURL = (trimmedURL?.isEmpty == false) ? trimmedURL : nil
        let byteSize = content.utf8.count + (effectiveURL?.utf8.count ?? 0)
        do {
            try db.execute(
                """
                INSERT OR REPLACE INTO cached_chapters (
                    cache_key, chapter_index, content, reader_access_url, byte_size, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?);
                """,
                [
                    .text(cacheKey),
                    .int(chapterIndex),
                    .text(content),
                    .optionalText(effectiveURL),
                    .int(byteSize),
                    .double(Date().timeIntervalSince1970)
                ]
            )
        } catch {
            Logger.debug("[ChapterCacheDatabase] saveChapterPayload failed: \(error)")
        }
    }

    func removeChapter(cacheKey: String, chapterIndex: Int) {
        guard !cacheKey.isEmpty else { return }
        _ = try? db.execute(
            "DELETE FROM cached_chapters WHERE cache_key = ? AND chapter_index = ?;",
            [.text(cacheKey), .int(chapterIndex)]
        )
    }

    func isChapterCached(cacheKey: String, chapterIndex: Int) -> Bool {
        guard !cacheKey.isEmpty else { return false }
        let hit = (try? db.queryOne(
            "SELECT 1 FROM cached_chapters WHERE cache_key = ? AND chapter_index = ?;",
            [.text(cacheKey), .int(chapterIndex)]
        ) { $0.int(0) }) ?? nil
        return hit != nil
    }

    func clearBook(cacheKey: String) {
        guard !cacheKey.isEmpty else { return }
        try? db.inTransaction { db in
            try db.execute("DELETE FROM cached_chapters WHERE cache_key = ?;", [.text(cacheKey)])
            try db.execute("DELETE FROM cached_books WHERE cache_key = ?;", [.text(cacheKey)])
        }
    }

    func clearAllNetworkCaches() {
        do {
            try db.inTransaction { db in
                try db.execute("DELETE FROM cached_chapters;")
                try db.execute("DELETE FROM cached_books;")
            }
            db.checkpoint(truncate: false)
        } catch {
            Logger.error("[ChapterCacheDatabase] clearAllNetworkCaches failed: \(error)")
        }
    }

    func totalNetworkCacheBytes() -> Int64 {
        let chBytes = (try? db.queryOne("SELECT COALESCE(SUM(byte_size), 0) FROM cached_chapters;") { $0.int64(0) }) ?? 0
        let listBytes = (try? db.queryOne("SELECT COALESCE(SUM(byte_size), 0) FROM cached_books;") { $0.int64(0) }) ?? 0
        return chBytes + listBytes
    }

    // MARK: - Local Book Parsed Chapters & EPUB Bodies

    func getLocalChapters(bookId: String) -> [LocalChapter]? {
        guard !bookId.isEmpty else { return nil }
        guard let json = (try? db.queryOne(
            "SELECT chapters_json FROM local_book_chapters WHERE book_id = ?;",
            [.text(bookId)]
        ) { $0.text(0) }) ?? nil,
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([LocalChapter].self, from: data)
    }

    func saveLocalChapters(_ chapters: [LocalChapter], for bookId: String) {
        guard !bookId.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(chapters),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = try? db.execute(
            """
            INSERT OR REPLACE INTO local_book_chapters (book_id, chapters_json, byte_size, updated_at)
            VALUES (?, ?, ?, ?);
            """,
            [.text(bookId), .text(json), .int(data.count), .double(Date().timeIntervalSince1970)]
        )
    }

    func getLocalEpubBodies(bookId: String) -> [String]? {
        guard !bookId.isEmpty else { return nil }
        guard let rows = try? db.query(
            "SELECT chapter_index, content FROM local_epub_bodies WHERE book_id = ? ORDER BY chapter_index ASC;",
            [.text(bookId)],
            map: { ($0.int(0), $0.text(1) ?? "") }
        ), !rows.isEmpty else {
            return nil
        }
        return rows.map(\.1)
    }

    func getLocalEpubBody(bookId: String, chapterIndex: Int) -> String? {
        guard !bookId.isEmpty else { return nil }
        return (try? db.queryOne(
            "SELECT content FROM local_epub_bodies WHERE book_id = ? AND chapter_index = ?;",
            [.text(bookId), .int(chapterIndex)]
        ) { $0.text(0) }) ?? nil
    }

    func saveLocalEpubBodies(_ bodies: [String], for bookId: String) {
        guard !bookId.isEmpty else { return }
        try? db.inTransaction { db in
            try db.execute("DELETE FROM local_epub_bodies WHERE book_id = ?;", [.text(bookId)])
            for (idx, body) in bodies.enumerated() {
                try db.execute(
                    """
                    INSERT OR REPLACE INTO local_epub_bodies (book_id, chapter_index, content, byte_size)
                    VALUES (?, ?, ?, ?);
                    """,
                    [.text(bookId), .int(idx), .text(body), .int(body.utf8.count)]
                )
            }
        }
    }

    func removeLocalBookCache(bookId: String) {
        guard !bookId.isEmpty else { return }
        try? db.inTransaction { db in
            try db.execute("DELETE FROM local_book_chapters WHERE book_id = ?;", [.text(bookId)])
            try db.execute("DELETE FROM local_epub_bodies WHERE book_id = ?;", [.text(bookId)])
        }
    }

    // MARK: - One-Time Migration from Legacy File-Based ChapterCache & Local `_meta/`

    func migrateLegacyChapterCacheFilesOnce(
        legacyCacheDir: URL = ChapterCacheDatabase.defaultCacheDirectoryURL,
        knownBooks: [Book]
    ) {
        let metaKey = "migrated_legacy_chapter_files_v1"
        let already = (try? db.queryOne("SELECT v FROM cache_meta WHERE k = ?;", [.text(metaKey)]) { $0.text(0) }) ?? nil
        if already == "1" { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyCacheDir.path) else {
            _ = try? db.execute("INSERT OR REPLACE INTO cache_meta (k, v) VALUES (?, '1');", [.text(metaKey)])
            return
        }

        // Map legacy SHA256("0_<origin>@<bookUrl>") & SHA256("<origin>@<bookUrl>") -> canonical new cache_key.
        var dirNameToCacheKey: [String: String] = [:]
        for book in knownBooks {
            let newKey = book.chapterCacheKey
            let legacyZeroKey = "0_\(newKey)"
            dirNameToCacheKey[Self.sha256Hex(legacyZeroKey)] = newKey
            dirNameToCacheKey[Self.sha256Hex(newKey)] = newKey
        }

        let decoder = JSONDecoder()
        let subdirs = (try? fm.contentsOfDirectory(at: legacyCacheDir, includingPropertiesForKeys: nil)) ?? []

        // Stage file reads OUTSIDE the SQLite write lock and commit in small batches so concurrent readers/writers never stall.
        struct PendingBookList {
            let cacheKey: String
            let chapterCount: Int
            let lastChapterName: String?
            let json: String
            let byteSize: Int
        }
        struct PendingChapterRow {
            let cacheKey: String
            let chapterIndex: Int
            let content: String
            let accessURL: String?
            let byteSize: Int
        }

        let batchLimit = 200
        var bookBatch: [PendingBookList] = []
        var chapterBatch: [PendingChapterRow] = []

        func flushBatch() throws {
            guard !bookBatch.isEmpty || !chapterBatch.isEmpty else { return }
            let nowTs = Date().timeIntervalSince1970
            let booksToWrite = bookBatch
            let chaptersToWrite = chapterBatch
            bookBatch.removeAll(keepingCapacity: true)
            chapterBatch.removeAll(keepingCapacity: true)
            try db.inTransaction { db in
                for item in booksToWrite {
                    try db.execute(
                        """
                        INSERT OR IGNORE INTO cached_books (
                            cache_key, chapter_count, last_chapter_name, chapters_json, byte_size, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?);
                        """,
                        [
                            .text(item.cacheKey),
                            .int(item.chapterCount),
                            .optionalText(item.lastChapterName),
                            .text(item.json),
                            .int(item.byteSize),
                            .double(nowTs)
                        ]
                    )
                }
                for row in chaptersToWrite {
                    try db.execute(
                        """
                        INSERT OR IGNORE INTO cached_chapters (
                            cache_key, chapter_index, content, reader_access_url, byte_size, updated_at
                        ) VALUES (?, ?, ?, ?, ?, ?);
                        """,
                        [
                            .text(row.cacheKey),
                            .int(row.chapterIndex),
                            .text(row.content),
                            .optionalText(row.accessURL),
                            .int(row.byteSize),
                            .double(nowTs)
                        ]
                    )
                }
            }
        }

        do {
            for dir in subdirs where dir.hasDirectoryPath {
                guard let cacheKey = dirNameToCacheKey[dir.lastPathComponent] else { continue }
                let listURL = dir.appendingPathComponent("chapter_list.json")
                if let data = try? Data(contentsOf: listURL),
                   let chapters = try? decoder.decode([Chapter].self, from: data),
                   let json = String(data: data, encoding: .utf8) {
                    bookBatch.append(PendingBookList(
                        cacheKey: cacheKey,
                        chapterCount: chapters.count,
                        lastChapterName: chapters.last?.name,
                        json: json,
                        byteSize: data.count
                    ))
                }
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                for file in files {
                    let base = file.deletingPathExtension().lastPathComponent
                    guard file.pathExtension == "txt",
                          base.hasPrefix("chapter_"),
                          let chIdx = Int(base.dropFirst("chapter_".count)),
                          var content = try? String(contentsOf: file, encoding: .utf8),
                          !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    // Losslessly rehydrate legacy `\u{200B}` + `comments_N.json` if present.
                    let commentsURL = dir.appendingPathComponent("comments_\(chIdx).json")
                    if fm.fileExists(atPath: commentsURL.path),
                       content.contains("\u{200B}"),
                       let cData = try? Data(contentsOf: commentsURL),
                       let legacyComments = try? decoder.decode([ParagraphComment].self, from: cData) {
                        content = CayImgTagParser.rehydrateLegacyCachedContent(content, legacyComments: legacyComments)
                    }
                    var accessURL: String? = nil
                    let metaURL = dir.appendingPathComponent("metadata_\(chIdx).json")
                    if let mData = try? Data(contentsOf: metaURL),
                       let obj = try? JSONSerialization.jsonObject(with: mData) as? [String: Any],
                       let raw = (obj["readerAccessURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !raw.isEmpty {
                        accessURL = raw
                    }
                    chapterBatch.append(PendingChapterRow(
                        cacheKey: cacheKey,
                        chapterIndex: chIdx,
                        content: content,
                        accessURL: accessURL,
                        byteSize: content.utf8.count + (accessURL?.utf8.count ?? 0)
                    ))
                    if chapterBatch.count >= batchLimit {
                        try flushBatch()
                    }
                }
            }
            try flushBatch()
            _ = try db.execute("INSERT OR REPLACE INTO cache_meta (k, v) VALUES (?, '1');", [.text(metaKey)])
            // Remove migrated legacy hashed subdirectories (leave ChapterCache.sqlite* untouched).
            for dir in subdirs where dir.hasDirectoryPath {
                try? fm.removeItem(at: dir)
            }
        } catch {
            Logger.error("[ChapterCacheDatabase] Legacy chapter cache file migration failed: \(error)")
        }
    }

    func migrateLegacyLocalMetaFilesOnce(metaDirectory: URL) {
        let metaKey = "migrated_legacy_local_meta_v1"
        let already = (try? db.queryOne("SELECT v FROM cache_meta WHERE k = ?;", [.text(metaKey)]) { $0.text(0) }) ?? nil
        if already == "1" { return }

        let fm = FileManager.default
        guard fm.fileExists(atPath: metaDirectory.path) else {
            _ = try? db.execute("INSERT OR REPLACE INTO cache_meta (k, v) VALUES (?, '1');", [.text(metaKey)])
            return
        }
        let files = (try? fm.contentsOfDirectory(at: metaDirectory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()

        // Decode legacy files outside the SQLite write lock, then commit per-file short transactions.
        do {
            for file in files {
                let name = file.lastPathComponent
                if name.hasSuffix("_chapters.json") {
                    let bookId = String(name.dropLast("_chapters.json".count))
                    if let data = try? Data(contentsOf: file),
                       (try? decoder.decode([LocalChapter].self, from: data)) != nil,
                       let json = String(data: data, encoding: .utf8) {
                        _ = try db.execute(
                            "INSERT OR IGNORE INTO local_book_chapters (book_id, chapters_json, byte_size, updated_at) VALUES (?, ?, ?, ?);",
                            [.text(bookId), .text(json), .int(data.count), .double(Date().timeIntervalSince1970)]
                        )
                    }
                } else if name.hasSuffix("_epub_bodies.json") {
                    let bookId = String(name.dropLast("_epub_bodies.json".count))
                    if let data = try? Data(contentsOf: file),
                       let bodies = try? decoder.decode([String].self, from: data) {
                        try db.inTransaction { db in
                            for (idx, body) in bodies.enumerated() {
                                try db.execute(
                                    "INSERT OR IGNORE INTO local_epub_bodies (book_id, chapter_index, content, byte_size) VALUES (?, ?, ?, ?);",
                                    [.text(bookId), .int(idx), .text(body), .int(body.utf8.count)]
                                )
                            }
                        }
                    }
                }
            }
            _ = try db.execute("INSERT OR REPLACE INTO cache_meta (k, v) VALUES (?, '1');", [.text(metaKey)])
            for file in files where file.lastPathComponent.hasSuffix("_chapters.json") || file.lastPathComponent.hasSuffix("_epub_bodies.json") {
                try? fm.removeItem(at: file)
            }
        } catch {
            Logger.error("[ChapterCacheDatabase] Legacy local _meta migration failed: \(error)")
        }
    }

    private static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
