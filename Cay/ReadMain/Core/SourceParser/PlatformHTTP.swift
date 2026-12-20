import Foundation

/// Pure-platform shared URLSession pool for non-Cay app downloads (SmartImport, ReplaceRule import, WebDAV).
/// Production Cay book-source HTTP runs 100% on OpenJDK OkHttp 5.3.2.
nonisolated enum PlatformHTTP {
    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60.0
        config.timeoutIntervalForResource = 300.0
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: config, delegate: TrustAllCertsDelegate.shared, delegateQueue: nil)
    }()

    static func clearSearchCaches() {
        URLCache.shared.removeAllCachedResponses()
        SourceParserMemoryReclaimer.relieveAllocator(reason: "PlatformHTTP.search")
    }

    static func clearIdleRuntimeCaches() {
        URLCache.shared.removeAllCachedResponses()
        CayCoreEngineRuntime.trimMemory()
        SourceParserMemoryReclaimer.relieveAllocator(reason: "PlatformHTTP.idle")
    }

    static func clearBatchRefreshCaches() {
        URLCache.shared.removeAllCachedResponses()
        SourceParserMemoryReclaimer.relieveAllocator(reason: "PlatformHTTP.bookshelf-refresh")
    }

    static func makeSmartURL(_ raw: String) -> URL? {
        URL.smart(from: raw)
    }
}
