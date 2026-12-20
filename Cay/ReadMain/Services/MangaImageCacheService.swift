import UIKit
import PDFKit

/// 漫画页面图片缓存服务（书源图片 100% 走 JVM 单次二进制 RPC，含章节上下文与 imageDecode 解密）
actor MangaImageCacheService {
    static let shared = MangaImageCacheService()

    private struct ImageLoadResult {
        let image: UIImage
        let diskData: Data?
    }

    nonisolated private let memoryCache = UncheckedLockedState(NSCache<NSString, UIImage>())
    private let fileManager = FileManager.default
    private let cacheDirectory: URL?
    private let diskQueue = AsyncSerialQueue()
    private var cacheEpoch: UInt64 = 0
    private var activeTasks: [String: (id: UUID, task: Task<ImageLoadResult?, Never>)] = [:]
    private let preloadGate = AsyncPermitGate(maxConcurrent: 4)

    private init() {
        memoryCache.withValue { cache in
            cache.countLimit = 80
            cache.totalCostLimit = 100 * 1024 * 1024
        }
        if let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = cacheDir.appendingPathComponent("MangaPages", isDirectory: true)
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            cacheDirectory = dir
        } else {
            cacheDirectory = nil
        }
    }

    // MARK: - 获取图片（内存 → 磁盘 → 网络）

    func getImage(
        url: String,
        headers: [String: String] = [:],
        requestContext: MangaImageRequestContext? = nil,
        progress: (@Sendable (Float) -> Void)? = nil
    ) async -> UIImage? {
        let key = cacheKey(for: url, requestContext: requestContext)
        if let cached = memoryCache.withValue({ $0.object(forKey: key as NSString) }) { return cached }
        let startEpoch = cacheEpoch
        let dir = cacheDirectory
        if let diskImage = await BlockingIOExecutor.run({
            Self.loadFromDiskOffActor(directory: dir, key: key)
        }) {
            if cacheEpoch == startEpoch {
                storeMemory(diskImage, key: key)
            }
            return diskImage
        }
        if let existing = activeTasks[key] { return await existing.task.value?.image }

        let task = startFetchTask(key: key, url: url, headers: headers, requestContext: requestContext, progress: progress)
        return await task.value?.image
    }

    func preloadImages(urls: [String], headers: [String: String] = [:], requestContext: MangaImageRequestContext? = nil) {
        for url in urls { preloadImage(url: url, headers: headers, requestContext: requestContext) }
    }

    func preloadImages(pages: [MangaPage]) {
        for page in pages { preloadImage(url: page.imageURL, headers: [:], requestContext: page.imageRequestContext) }
    }

    private func preloadImage(url: String, headers: [String: String], requestContext: MangaImageRequestContext?) {
        let key = cacheKey(for: url, requestContext: requestContext)
        if memoryCache.withValue({ $0.object(forKey: key as NSString) }) != nil { return }
        if diskCacheExists(key: key) || activeTasks[key] != nil { return }
        let taskId = UUID()
        let startEpoch = cacheEpoch
        let task = Task<ImageLoadResult?, Never> { [weak self] in
            guard let self else { return nil }
            defer { Task { await self.removeActiveTask(key: key, id: taskId) } }
            do {
                try await self.preloadGate.acquire()
            } catch {
                return nil
            }
            defer { Task { await self.preloadGate.release() } }
            guard !Task.isCancelled else { return nil }
            let result = await self.loadFromSource(url: url, headers: headers, requestContext: requestContext, progress: nil)
            guard !Task.isCancelled else { return nil }
            if let result {
                await self.commitLoadedResult(result, key: key, expectedEpoch: startEpoch)
            }
            return result
        }
        activeTasks[key] = (taskId, task)
    }

    func cancelLoad(for url: String, requestContext: MangaImageRequestContext? = nil) {
        let key = cacheKey(for: url, requestContext: requestContext)
        activeTasks.removeValue(forKey: key)?.task.cancel()
    }

    @discardableResult
    private func startFetchTask(
        key: String,
        url: String,
        headers: [String: String],
        requestContext: MangaImageRequestContext?,
        progress: (@Sendable (Float) -> Void)?
    ) -> Task<ImageLoadResult?, Never> {
        let taskId = UUID()
        let startEpoch = cacheEpoch
        let task = Task<ImageLoadResult?, Never> { [weak self] in
            guard let self else { return nil }
            defer { Task { await self.removeActiveTask(key: key, id: taskId) } }
            let result = await self.loadFromSource(url: url, headers: headers, requestContext: requestContext, progress: progress)
            guard !Task.isCancelled else { return nil }
            if let result {
                await self.commitLoadedResult(result, key: key, expectedEpoch: startEpoch)
            }
            return result
        }
        activeTasks[key] = (taskId, task)
        return task
    }

    private func commitLoadedResult(_ result: ImageLoadResult, key: String, expectedEpoch: UInt64) {
        guard cacheEpoch == expectedEpoch else { return }
        storeMemory(result.image, key: key)
        if let diskData = result.diskData, let dir = cacheDirectory {
            diskQueue.enqueue(priority: .utility) {
                await BlockingIOExecutor.run {
                    try? diskData.write(to: dir.appendingPathComponent(key), options: .atomic)
                }
            }
        }
    }

    private func removeActiveTask(key: String, id: UUID) {
        if activeTasks[key]?.id == id {
            activeTasks.removeValue(forKey: key)
        }
    }

    nonisolated private func storeMemory(_ image: UIImage, key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memoryCache.withValue { $0.setObject(image, forKey: key as NSString, cost: cost) }
    }

    nonisolated func getCachedImage(for url: String, requestContext: MangaImageRequestContext? = nil) -> UIImage? {
        let key = cacheKey(for: url, requestContext: requestContext)
        return memoryCache.withValue { $0.object(forKey: key as NSString) }
    }

    nonisolated func trimMemoryCache() {
        memoryCache.withValue { $0.removeAllObjects() }
    }

    func clearAll() {
        cacheEpoch &+= 1
        let pending = activeTasks
        activeTasks.removeAll()
        for (_, entry) in pending {
            entry.task.cancel()
        }
        memoryCache.withValue { $0.removeAllObjects() }
        if let dir = cacheDirectory {
            diskQueue.enqueue(priority: .utility) {
                await BlockingIOExecutor.run {
                    let fm = FileManager.default
                    try? fm.removeItem(at: dir)
                    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
            }
        }
    }

    func formattedCacheSize() async -> String {
        guard let dir = cacheDirectory else { return "0 bytes" }
        await diskQueue.drain()
        return await BlockingIOExecutor.run {
            dir.directorySizeBytes().formattedByteSize
        }
    }

    // MARK: - Private

    private func loadFromSource(
        url: String,
        headers: [String: String],
        requestContext: MangaImageRequestContext?,
        progress: (@Sendable (Float) -> Void)?
    ) async -> ImageLoadResult? {
        if let request = PDFPageImageSource.parse(url) {
            let fileURL = PDFPageImageSource.fileURL(for: request.fileName)
            let pageIndex = request.pageIndex
            return await BlockingIOExecutor.run {
                guard let document = PDFDocument(url: fileURL),
                      let image = PDFPageImageSource.renderPage(document: document, pageIndex: pageIndex) else {
                    return nil
                }
                return ImageLoadResult(image: image, diskData: image.pngData())
            }
        }

        // 书源漫画图片走 Cay 引擎单次二进制抓取（含完整 chapter 上下文 + 章节绝对 baseUrl + coverDecodeJs 解密）
        if let requestContext {
            do {
                let imageData = try await CayFetchService.fetchDecodedImageBytes(
                    source: requestContext.source,
                    book: requestContext.book,
                    chapter: requestContext.chapter,
                    ruleUrl: url,
                    baseUrl: requestContext.chapterBaseUrl,
                    isCover: false
                )
                guard !imageData.isEmpty else { return nil }
                progress?(1.0)
                return await BlockingIOExecutor.run {
                    guard let image = UIImage(data: imageData) else { return nil }
                    return ImageLoadResult(image: image, diskData: imageData)
                }
            } catch {
                Logger.warning("[MangaImage] jvm-request-error error=\(error.localizedDescription) url=\(url.prefix(180))", module: .reader)
                return nil
            }
        }

        // 无书源上下文（本地/直链）回退到共享 PlatformHTTP.sharedSession
        guard let requestURL = URL.smart(from: url) else { return nil }
        var request = URLRequest(url: requestURL, timeoutInterval: NetworkConstants.imageRequestTimeout)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        do {
            let (data, response) = try await PlatformHTTP.sharedSession.data(for: request)
            progress?(1.0)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
            return await BlockingIOExecutor.run {
                guard let image = UIImage(data: data) else { return nil }
                return ImageLoadResult(image: image, diskData: data)
            }
        } catch {
            Logger.warning("[MangaImage] request-error error=\(error.localizedDescription) url=\(url.prefix(180))", module: .reader)
            return nil
        }
    }

    private nonisolated static func loadFromDiskOffActor(directory: URL?, key: String) -> UIImage? {
        guard let dir = directory else { return nil }
        let fileURL = dir.appendingPathComponent(key)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return UIImage(data: data)
    }

    private nonisolated func cacheKey(for url: String, requestContext: MangaImageRequestContext? = nil) -> String {
        if let requestContext {
            let rule = requestContext.imageDecodeRule ?? ""
            let seed = "manga-v2\u{0}\(url)\u{0}\(requestContext.source.id)\u{0}\(requestContext.chapterBaseUrl)\u{0}\(rule)"
            let prefix = rule.isEmpty ? "original-v2" : "decoded-v2"
            return "\(prefix)-\(seed.sha256Hex(prefixBytes: 16))"
        }
        return "original-v1-\(url.sha256Hex(prefixBytes: 16))"
    }

    private func loadFromDisk(key: String) -> UIImage? {
        guard let dir = cacheDirectory,
              let data = try? Data(contentsOf: dir.appendingPathComponent(key)) else { return nil }
        return UIImage(data: data)
    }

    private func diskCacheExists(key: String) -> Bool {
        guard let dir = cacheDirectory else { return false }
        return fileManager.fileExists(atPath: dir.appendingPathComponent(key).path)
    }

    private func saveToDisk(data: Data, key: String) {
        guard let dir = cacheDirectory else { return }
        try? data.write(to: dir.appendingPathComponent(key), options: .atomic)
    }
}
