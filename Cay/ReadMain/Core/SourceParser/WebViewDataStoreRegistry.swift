import CryptoKit
import Foundation
import WebKit

/// Provides deterministic, persistent per-source `WKWebsiteDataStore` instances on iOS 17+
/// so `LoginWebView`, `InteractiveBrowserWebView`, and `BackstageWebView` share `localStorage`,
/// `IndexedDB`, HTTP cache (`cacheFirst`), and cookies within the same book source while staying
/// 100% isolated across different book sources.
@MainActor
enum WebViewDataStoreRegistry {
    static let maxCachedStores = 16
    private static var storeCache: [String: WKWebsiteDataStore] = [:]
    private static var accessOrder: [String] = []
    private static let persistedKeysDefaultsKey = "cay.wkdatastore.knownKeys.v1"

    private static func recordPersistedKey(_ key: String) {
        var set = Set(UserDefaults.standard.stringArray(forKey: persistedKeysDefaultsKey) ?? [])
        if set.insert(key).inserted {
            UserDefaults.standard.set(Array(set), forKey: persistedKeysDefaultsKey)
        }
    }

    private static func touchKey(_ key: String) {
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
        while accessOrder.count > maxCachedStores {
            let evicted = accessOrder.removeFirst()
            storeCache.removeValue(forKey: evicted)
        }
    }

    static func trimMemoryCache() {
        storeCache.removeAll(keepingCapacity: false)
        accessOrder.removeAll(keepingCapacity: false)
    }

    static var cachedStoreCountForTesting: Int {
        storeCache.count
    }

    static func clearKnownPersistedKeys() {
        UserDefaults.standard.removeObject(forKey: persistedKeysDefaultsKey)
        storeCache.removeAll()
        accessOrder.removeAll()
    }

    static func normalizedKey(for sourceUrl: String?) -> String? {
        guard let raw = sourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let host = CookiePersistenceService.cookieHost(from: raw), !host.isEmpty {
            return host.lowercased()
        }
        return raw.lowercased()
    }

    static func deterministicUUID(for key: String) -> UUID {
        let digest = SHA256.hash(data: Data("cay.wkdatastore.v1:\(key)".utf8))
        var bytes = Array(digest.prefix(16))
        // RFC 4122 version 5 & variant bits
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    static func dataStore(forSourceUrl sourceUrl: String?) -> WKWebsiteDataStore {
        guard let key = normalizedKey(for: sourceUrl) else {
            return .default()
        }
        if let cached = storeCache[key] {
            touchKey(key)
            return cached
        }
        if #available(iOS 17.0, *) {
            let uuid = deterministicUUID(for: key)
            let store = WKWebsiteDataStore(forIdentifier: uuid)
            storeCache[key] = store
            touchKey(key)
            recordPersistedKey(key)
            return store
        } else {
            return .default()
        }
    }

    static func allPersistedAndKnownStores() async -> [WKWebsiteDataStore] {
        var result = allKnownStores()
        if #available(iOS 17.0, *) {
            let savedKeys = UserDefaults.standard.stringArray(forKey: persistedKeysDefaultsKey) ?? []
            for key in savedKeys {
                let store = dataStore(forSourceUrl: key)
                if !result.contains(where: { $0 === store }) { result.append(store) }
            }
            let ids = await WKWebsiteDataStore.allDataStoreIdentifiers
            for uuid in ids {
                let store = WKWebsiteDataStore(forIdentifier: uuid)
                if !result.contains(where: { $0 === store }) { result.append(store) }
            }
        }
        return result
    }

    static func allKnownStores(including sourceUrl: String? = nil) -> [WKWebsiteDataStore] {
        var result: [WKWebsiteDataStore] = []
        if let sourceUrl, let key = normalizedKey(for: sourceUrl) {
            result.append(dataStore(forSourceUrl: key))
        }
        for store in storeCache.values where !result.contains(where: { $0 === store }) {
            result.append(store)
        }
        let def = WKWebsiteDataStore.default()
        if !result.contains(where: { $0 === def }) {
            result.append(def)
        }
        return result
    }

    static func clearData(forSourceUrl sourceUrl: String) async {
        let store = dataStore(forSourceUrl: sourceUrl)
        let cookies = await store.httpCookieStore.allCookies()
        for cookie in cookies {
            await store.httpCookieStore.deleteCookie(cookie)
        }
        await store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: Date.distantPast
        )
    }
}
