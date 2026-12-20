import CryptoKit
import Foundation

nonisolated final class HttpTtsAudioCache: Sendable {
    static let shared = HttpTtsAudioCache()

    private static let maxEntries = 128
    private static let maxTotalBytes = 32 * 1024 * 1024 // 32 MB

    private struct CacheKey: Hashable, Sendable {
        let sourceID: Int64
        let hash: String
    }

    private struct State: Sendable {
        var entries: [CacheKey: Data] = [:]
        var accessOrder: [CacheKey] = []
        var totalBytes: Int = 0
    }

    private let storage = LockedState(State())

    func data(source: HttpTts, text: String, speechRate: Float) -> Data? {
        let k = CacheKey(sourceID: source.numericId, hash: key(source: source, text: text, speechRate: speechRate))
        return storage.withValue { state in
            guard let data = state.entries[k] else { return nil }
            if let idx = state.accessOrder.firstIndex(of: k) {
                state.accessOrder.remove(at: idx)
            }
            state.accessOrder.append(k)
            return data
        }
    }

    func insert(_ data: Data, source: HttpTts, text: String, speechRate: Float) {
        guard !data.isEmpty, data.count <= Self.maxTotalBytes else { return }
        let k = CacheKey(sourceID: source.numericId, hash: key(source: source, text: text, speechRate: speechRate))
        storage.withValue { state in
            if let existing = state.entries[k] {
                state.totalBytes -= existing.count
                if let idx = state.accessOrder.firstIndex(of: k) {
                    state.accessOrder.remove(at: idx)
                }
            }
            state.entries[k] = data
            state.totalBytes += data.count
            state.accessOrder.append(k)

            while (state.entries.count > Self.maxEntries || state.totalBytes > Self.maxTotalBytes),
                  !state.accessOrder.isEmpty {
                let oldest = state.accessOrder.removeFirst()
                if let evicted = state.entries.removeValue(forKey: oldest) {
                    state.totalBytes = max(0, state.totalBytes - evicted.count)
                }
            }
        }
    }

    func remove(sourceID: Int64) {
        storage.withValue { state in
            state.accessOrder.removeAll { key in
                guard key.sourceID == sourceID else { return false }
                if let removed = state.entries.removeValue(forKey: key) {
                    state.totalBytes = max(0, state.totalBytes - removed.count)
                }
                return true
            }
        }
    }

    func remove(source: HttpTts, text: String, speechRate: Float) {
        let k = CacheKey(sourceID: source.numericId, hash: key(source: source, text: text, speechRate: speechRate))
        storage.withValue { state in
            if let removed = state.entries.removeValue(forKey: k) {
                state.totalBytes = max(0, state.totalBytes - removed.count)
            }
            state.accessOrder.removeAll { $0 == k }
        }
    }

    func trimMemoryCache() {
        clear()
    }

    func clear() {
        storage.value = State()
    }

    var count: Int {
        storage.withValue { $0.entries.count }
    }

    var totalBytes: Int {
        storage.withValue { $0.totalBytes }
    }

    var formattedSize: String {
        let (entryCount, bytes) = storage.withValue { ($0.entries.count, $0.totalBytes) }
        guard entryCount > 0 else { return "无缓存" }
        let formattedBytes = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
        return "\(entryCount) 段 (\(formattedBytes))"
    }

    private func key(source: HttpTts, text: String, speechRate: Float) -> String {
        let raw = "\(source.numericId)|\(source.lastUpdateTime ?? 0)|\(source.url)|\(speechRate)|\(text)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
