import Foundation

nonisolated protocol DatedCacheEntry: Sendable, Codable {
    var date: Date { get }
}

/// 泛型内存 + 磁盘 TTL 缓存（合并原先重复的 ExploreFeedCacheStore 与 ExploreListCacheStore）
nonisolated final class DiskTTLCache<Entry: DatedCacheEntry>: @unchecked Sendable {
    private struct CacheState {
        var entries: [String: Entry] = [:]
        var keyEpochs: [String: UInt64] = [:]
        var globalEpoch: UInt64 = 0
        var removedKeysAtEpoch: [String: UInt64] = [:]
    }

    private let state = LockedState(CacheState())
    private let directory: URL?
    private let diskQueue = AsyncSerialQueue()

    init(folderName: String) {
        let fm = FileManager.default
        if let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = base.appendingPathComponent(folderName, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            self.directory = dir
        } else {
            self.directory = nil
        }
    }

    private func fileURL(for key: String) -> URL? {
        directory?.appendingPathComponent("\(key.sha256Hex()).json")
    }

    func entry(for source: BookSource, ttl: TimeInterval) -> Entry? {
        let key = source.id
        let snapshot: (entry: Entry?, keyEpoch: UInt64, globalEpoch: UInt64, recentlyRemoved: Bool) = state.withValue { s in
            if let cached = s.entries[key] {
                return (cached, s.keyEpochs[key] ?? 0, s.globalEpoch, false)
            }
            let removed = s.removedKeysAtEpoch[key] != nil || s.globalEpoch > 0 && s.keyEpochs[key] == nil
            return (nil, s.keyEpochs[key] ?? 0, s.globalEpoch, removed)
        }
        if let cached = snapshot.entry {
            return Date().timeIntervalSince(cached.date) < ttl ? cached : nil
        }
        if snapshot.recentlyRemoved {
            return nil
        }
        guard let url = fileURL(for: key),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        let accepted = state.withValue { s -> Bool in
            guard s.globalEpoch == snapshot.globalEpoch,
                  (s.keyEpochs[key] ?? 0) == snapshot.keyEpoch,
                  s.removedKeysAtEpoch[key] == nil else {
                return false
            }
            s.entries[key] = decoded
            return true
        }
        guard accepted else { return nil }
        return Date().timeIntervalSince(decoded.date) < ttl ? decoded : nil
    }

    func put(_ entry: Entry, for source: BookSource) {
        let key = source.id
        let (expectedKeyEpoch, expectedGlobalEpoch) = state.withValue { s -> (UInt64, UInt64) in
            s.entries[key] = entry
            s.removedKeysAtEpoch.removeValue(forKey: key)
            let nextKeyEpoch = (s.keyEpochs[key] ?? 0) &+ 1
            s.keyEpochs[key] = nextKeyEpoch
            return (nextKeyEpoch, s.globalEpoch)
        }
        let url = fileURL(for: key)
        let dir = directory
        diskQueue.enqueue(priority: .utility) { [weak self] in
            guard let self else { return }
            let stillCurrent = self.state.withValue { s in
                s.globalEpoch == expectedGlobalEpoch && (s.keyEpochs[key] ?? 0) == expectedKeyEpoch
            }
            guard stillCurrent else { return }
            await BlockingIOExecutor.run {
                guard let url else { return }
                if let dir {
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                if let data = try? JSONEncoder().encode(entry) {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    func remove(for source: BookSource) { remove(sourceID: source.id) }

    func remove(sourceID: String) {
        let (expectedKeyEpoch, expectedGlobalEpoch) = state.withValue { s -> (UInt64, UInt64) in
            s.entries.removeValue(forKey: sourceID)
            let nextKeyEpoch = (s.keyEpochs[sourceID] ?? 0) &+ 1
            s.keyEpochs[sourceID] = nextKeyEpoch
            s.removedKeysAtEpoch[sourceID] = nextKeyEpoch
            return (nextKeyEpoch, s.globalEpoch)
        }
        let url = fileURL(for: sourceID)
        diskQueue.enqueue(priority: .utility) { [weak self] in
            guard let self else { return }
            let stillRemoved = self.state.withValue { s in
                s.globalEpoch == expectedGlobalEpoch && (s.keyEpochs[sourceID] ?? 0) == expectedKeyEpoch
            }
            guard stillRemoved else { return }
            await BlockingIOExecutor.run {
                if let url { try? FileManager.default.removeItem(at: url) }
            }
            self.state.withValue { s in
                if s.removedKeysAtEpoch[sourceID] == expectedKeyEpoch {
                    s.removedKeysAtEpoch.removeValue(forKey: sourceID)
                }
            }
        }
    }

    func removeAll() {
        let expectedGlobalEpoch = state.withValue { s -> UInt64 in
            s.entries.removeAll()
            s.keyEpochs.removeAll()
            s.removedKeysAtEpoch.removeAll()
            s.globalEpoch &+= 1
            return s.globalEpoch
        }
        let dir = directory
        diskQueue.enqueue(priority: .utility) { [weak self] in
            guard let self else { return }
            let stillCurrent = self.state.withValue { $0.globalEpoch == expectedGlobalEpoch }
            guard stillCurrent else { return }
            await BlockingIOExecutor.run {
                if let dir { try? FileManager.default.removeItem(at: dir) }
            }
        }
    }
}

nonisolated struct ExploreFeedCacheEntry: DatedCacheEntry {
    let filters: [ExploreCategory]
    let actionControls: [ExploreCategory]
    let groups: [ExploreCategoryGroup]
    let infoMap: [String: String]?
    let sectionBooks: [String: [Book]]
    let date: Date
}

nonisolated enum ExploreFeedCacheStore {
    static let ttl: TimeInterval = 24 * 60 * 60
    private static let cache = DiskTTLCache<ExploreFeedCacheEntry>(folderName: "ExploreFeedCache")

    static func entry(for source: BookSource, ttl: TimeInterval = ttl) -> ExploreFeedCacheEntry? { cache.entry(for: source, ttl: ttl) }
    static func put(_ entry: ExploreFeedCacheEntry, for source: BookSource) { cache.put(entry, for: source) }
    static func remove(for source: BookSource) { cache.remove(for: source) }
    static func remove(sourceID: String) { cache.remove(sourceID: sourceID) }
    static func removeAll() { cache.removeAll() }
}

nonisolated struct ExploreListCacheEntry: DatedCacheEntry {
    let groups: [ExploreCategoryGroup]
    let filters: [ExploreCategory]
    let actionControls: [ExploreCategory]
    let infoMap: [String: String]?
    let selectedCategoryID: String
    let books: [Book]
    let date: Date
}

nonisolated enum ExploreListCacheStore {
    private static let cache = DiskTTLCache<ExploreListCacheEntry>(folderName: "ExploreListCache")

    static func entry(for source: BookSource, ttl: TimeInterval) -> ExploreListCacheEntry? { cache.entry(for: source, ttl: ttl) }
    static func put(_ entry: ExploreListCacheEntry, for source: BookSource) { cache.put(entry, for: source) }
    static func remove(for source: BookSource) { cache.remove(for: source) }
    static func remove(sourceID: String) { cache.remove(sourceID: sourceID) }
    static func removeAll() { cache.removeAll() }
}
