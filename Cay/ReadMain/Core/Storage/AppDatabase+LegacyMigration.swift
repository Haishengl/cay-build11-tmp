import Foundation

// MARK: - One-Time Lossless Legacy JSON & UserDefaults Migration

nonisolated extension AppDatabase {
    private static let legacyMigrationV1Key = "migrated_legacy_v1"

    func migrateLegacyDataOnce(paths: LegacyPaths, defaults: UserDefaults?) {
        if getMeta(Self.legacyMigrationV1Key) == "1" { return }

        let fm = FileManager.default
        let bookServiceDir = paths.appSupportDir.appendingPathComponent("BookService", isDirectory: true)
        let replaceRuleDir = paths.appSupportDir.appendingPathComponent("ReplaceRuleService", isDirectory: true)
        let statsDir = paths.appSupportDir.appendingPathComponent("ReadingStatistics", isDirectory: true)

        let bookSourcesURL = paths.documentsDir.appendingPathComponent("BookSources.json")
        let bookSourcesBackupURL = paths.documentsDir.appendingPathComponent("BookSources.backup.json")
        let bookshelfURL = bookServiceDir.appendingPathComponent("bookshelf.json")
        let groupsURL = bookServiceDir.appendingPathComponent("groups.json")
        let readTimesURL = bookServiceDir.appendingPathComponent("readtimes.json")
        let pinnedBooksURL = bookServiceDir.appendingPathComponent("pinnedbooks.json")
        let pinnedExploreURL = bookServiceDir.appendingPathComponent("pinnedexplore.json")
        let bookmarksURL = bookServiceDir.appendingPathComponent("bookmarks.json")
        let replaceRulesURL = replaceRuleDir.appendingPathComponent("replace_rules.json")
        let statsURL = statsDir.appendingPathComponent("records.json")
        let localBooksURL = paths.documentsDir.appendingPathComponent("local_books_metadata.json")
        let chapterRulesURL = paths.documentsDir.appendingPathComponent("chapter_rules.json")

        let legacyFiles: [(url: URL, archiveName: String)] = [
            (bookSourcesURL, "BookSources.json"),
            (bookSourcesBackupURL, "BookSources.backup.json"),
            (bookshelfURL, "bookshelf.json"),
            (groupsURL, "groups.json"),
            (readTimesURL, "readtimes.json"),
            (pinnedBooksURL, "pinnedbooks.json"),
            (pinnedExploreURL, "pinnedexplore.json"),
            (bookmarksURL, "bookmarks.json"),
            (replaceRulesURL, "replace_rules.json"),
            (statsURL, "records.json"),
            (localBooksURL, "local_books_metadata.json"),
            (chapterRulesURL, "chapter_rules.json")
        ]

        // Stage 1: Read & decode all legacy JSON files and UserDefaults blobs OUTSIDE the SQLite write lock.
        let decoder = JSONDecoder()
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        let sources = Self.loadLegacyBookSources(primary: bookSourcesURL, backup: bookSourcesBackupURL)
        let readTimes: [String: Double] = {
            guard let data = try? Data(contentsOf: readTimesURL),
                  let dict = try? decoder.decode([String: Double].self, from: data) else { return [:] }
            return dict
        }()
        let pinnedIds: Set<String> = {
            guard let data = try? Data(contentsOf: pinnedBooksURL),
                  let arr = try? decoder.decode([String].self, from: data) else { return [] }
            return Set(arr)
        }()
        let decodedBooks: [Book] = {
            guard let data = try? Data(contentsOf: bookshelfURL),
                  let books = try? decoder.decode([Book].self, from: data) else { return [] }
            var seenIds = Set<String>()
            var result: [Book] = []
            for var book in books {
                book.normalizeBookIdIfNeeded()
                guard !book.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !book.bookname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seenIds.insert(book.id).inserted else { continue }
                if let ts = readTimes[book.id], ts > 0 {
                    book.lastReadTime = Date(timeIntervalSince1970: ts)
                }
                if pinnedIds.contains(book.id) {
                    book.isPinned = true
                }
                result.append(book)
            }
            return result
        }()
        let decodedGroups: [BookGroup] = {
            guard let data = try? Data(contentsOf: groupsURL),
                  let groups = try? decoder.decode([BookGroup].self, from: data) else { return [] }
            return groups
        }()
        let decodedPinnedExplore: [String] = {
            guard let data = try? Data(contentsOf: pinnedExploreURL),
                  let pinned = try? decoder.decode([String].self, from: data) else { return [] }
            return pinned.map(Self.stripLegacyZeroPrefix).filter { !$0.isEmpty }
        }()
        let decodedBookmarks: [String: [Bookmark]] = {
            guard let data = try? Data(contentsOf: bookmarksURL),
                  let grouped = try? decoder.decode([String: [Bookmark]].self, from: data) else { return [:] }
            return grouped
        }()
        let decodedReplaceRules: [ReplaceRule] = {
            guard let data = try? Data(contentsOf: replaceRulesURL),
                  let rules = try? decoder.decode([ReplaceRule].self, from: data) else { return [] }
            return rules
        }()
        let decodedRecords: [ReadingRecord] = {
            guard let data = try? Data(contentsOf: statsURL),
                  let records = try? isoDecoder.decode([ReadingRecord].self, from: data) else { return [] }
            return records
        }()
        let decodedLocalBooks: [LocalBook] = {
            guard let data = try? Data(contentsOf: localBooksURL),
                  let localBooks = try? decoder.decode([LocalBook].self, from: data) else { return [] }
            return localBooks.map { book in
                var updated = book
                if pinnedIds.contains(book.id) {
                    updated.isPinned = true
                }
                return updated
            }
        }()
        let decodedChapterRules: [ChapterRule] = {
            guard let data = try? Data(contentsOf: chapterRulesURL),
                  let rules = try? decoder.decode([ChapterRule].self, from: data) else { return [] }
            return rules
        }()
        let decodedTtsRows: [(id: Int64, name: String, sortIndex: Int, rawJson: String)] = {
            guard let defaults,
                  let ttsData = defaults.data(forKey: "HttpTtsSources"),
                  let decoded = try? decoder.decode([HttpTts].self, from: ttsData) else { return [] }
            var seenNames = Set<String>()
            let encoder = JSONEncoder()
            var rows: [(Int64, String, Int, String)] = []
            for (idx, src) in decoded.enumerated() where seenNames.insert(src.name).inserted {
                if let encoded = try? encoder.encode(src),
                   let rawJson = String(data: encoded, encoding: .utf8) {
                    rows.append((src.numericId, src.name, idx, rawJson))
                }
            }
            return rows
        }()
        let highlightBlob = defaults?.data(forKey: "highlightLibrary") ?? defaults?.data(forKey: "highlightLibraryV4")
        let fontBlob = defaults?.data(forKey: "importedCustomFonts")
        let webdavBlob = defaults?.data(forKey: "BackupWebDAVConfigs")

        // Stage 2: Commit all decoded records in a single short atomic SQLite transaction.
        do {
            let nowTs = Date().timeIntervalSince1970
            try db.inTransaction { db in
                for (idx, src) in sources.enumerated() where !src.id.isEmpty {
                    try Self.upsertBookSourceLocked(db: db, source: src, sortIndex: idx)
                }

                for (order, book) in decodedBooks.enumerated() {
                    try Self.upsertBookLocked(db: db, book: book, sortOrder: order)
                }

                for (idx, g) in decodedGroups.enumerated() where !g.name.isEmpty {
                    try db.execute(
                        "INSERT OR IGNORE INTO book_groups (name, sort_order) VALUES (?, ?);",
                        [.text(g.name), .int(g.order ?? idx)]
                    )
                }

                for normalized in decodedPinnedExplore {
                    try db.execute(
                        "INSERT OR IGNORE INTO pinned_explore_sources (book_source_url) VALUES (?);",
                        [.text(normalized)]
                    )
                }

                for (bookKey, list) in decodedBookmarks where !bookKey.isEmpty {
                    for bm in list {
                        try db.execute(
                            """
                            INSERT OR IGNORE INTO bookmarks (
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

                for rule in decodedReplaceRules {
                    try Self.upsertReplaceRuleLocked(db: db, rule: rule)
                }

                for r in decodedRecords {
                    try db.execute(
                        """
                        INSERT OR IGNORE INTO reading_records (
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

                for book in decodedLocalBooks {
                    try Self.upsertLocalBookLocked(db: db, book: book)
                }

                for (idx, rule) in decodedChapterRules.enumerated() {
                    try db.execute(
                        "INSERT OR IGNORE INTO chapter_rules (id, name, pattern, sort_index) VALUES (?, ?, ?, ?);",
                        [.text(rule.id.uuidString), .text(rule.name), .text(rule.pattern), .int(idx)]
                    )
                }

                for row in decodedTtsRows {
                    try db.execute(
                        "INSERT OR IGNORE INTO http_tts (id, name, sort_index, raw_json) VALUES (?, ?, ?, ?);",
                        [.int(row.id), .text(row.name), .int(row.sortIndex), .text(row.rawJson)]
                    )
                }
                if let hlData = highlightBlob, !hlData.isEmpty {
                    try db.execute(
                        "INSERT OR IGNORE INTO app_blobs (k, v, updated_at) VALUES (?, ?, ?);",
                        [.text(BlobKey.highlightLibrary), .blob(hlData), .double(nowTs)]
                    )
                }
                if let fontData = fontBlob, !fontData.isEmpty {
                    try db.execute(
                        "INSERT OR IGNORE INTO app_blobs (k, v, updated_at) VALUES (?, ?, ?);",
                        [.text(BlobKey.importedCustomFonts), .blob(fontData), .double(nowTs)]
                    )
                }
                if let webdavData = webdavBlob, !webdavData.isEmpty {
                    try db.execute(
                        "INSERT OR IGNORE INTO app_blobs (k, v, updated_at) VALUES (?, ?, ?);",
                        [.text(BlobKey.backupWebDAVConfigs), .blob(webdavData), .double(nowTs)]
                    )
                }

                try db.execute(
                    "INSERT OR REPLACE INTO app_meta (k, v) VALUES (?, ?);",
                    [.text(Self.legacyMigrationV1Key), .text("1")]
                )
            }

            // Transaction committed cleanly — archive legacy JSON files as a safety net and slim down UserDefaults.
            let archiveDir = paths.appSupportDir
                .appendingPathComponent("Cay", isDirectory: true)
                .appendingPathComponent("LegacyMigratedBackup", isDirectory: true)
            for (srcURL, archiveName) in legacyFiles where fm.fileExists(atPath: srcURL.path) {
                try? fm.createDirectory(at: archiveDir, withIntermediateDirectories: true)
                let dstURL = archiveDir.appendingPathComponent(archiveName)
                try? fm.removeItem(at: dstURL)
                try? fm.moveItem(at: srcURL, to: dstURL)
            }
            if let defaults {
                defaults.removeObject(forKey: "HttpTtsSources")
                defaults.removeObject(forKey: "highlightLibrary")
                defaults.removeObject(forKey: "highlightLibraryV4")
                defaults.removeObject(forKey: "importedCustomFonts")
                defaults.removeObject(forKey: "BackupWebDAVConfigs")
            }
            Logger.info("[AppDatabase] Legacy JSON & UserDefaults migration completed cleanly.")
        } catch {
            Logger.error("[AppDatabase] Legacy migration failed (will retry on next launch): \(error)")
        }
    }

    private static func loadLegacyBookSources(primary: URL, backup: URL) -> [BookSource] {
        for url in [primary, backup] {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url),
                  !data.isEmpty else { continue }
            if let decoded = try? JSONDecoder().decode([BookSource].self, from: data), !decoded.isEmpty {
                return decoded
            }
            let robust = SourceService.decodeSourcesRobustStatic(from: data)
            if !robust.isEmpty {
                return robust
            }
        }
        return []
    }
}
