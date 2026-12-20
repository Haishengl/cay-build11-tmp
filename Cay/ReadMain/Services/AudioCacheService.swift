import Foundation
import CryptoKit

/// 听书音频文件磁盘缓存服务
///
/// 独立于 ChapterCacheService（文本）和 MangaImageCacheService（漫画图片），
/// 专为听书音频优化：
/// - 磁盘持久化（Caches/AudioChapters/）
/// - 按书 + 章节索引组织目录
/// - 支持预下载和缓存检查
/// - 播放时优先使用本地缓存文件，避免重复流式加载
actor AudioCacheService {
    static let shared = AudioCacheService()

    private let fileManager = FileManager.default
    private let cacheDirectory: URL?

    /// 进行中的下载任务，防止同一 URL 重复下载（携带唯一 taskId 防止过期任务清理新任务）
    private var activeTasks: [String: (id: UUID, task: Task<URL?, Never>)] = [:]
    private let diskQueue = AsyncSerialQueue()
    private var cacheEpoch: UInt64 = 0

    private init() {
        if let cacheDir = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = cacheDir.appendingPathComponent("AudioChapters", isDirectory: true)
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            cacheDirectory = dir
        } else {
            cacheDirectory = nil
        }
    }

    /// 支持的音频文件扩展名（AVPlayer 依赖真实扩展名识别容器格式，`.audio` 会触发 -11828）
    private static let supportedAudioExtensions = ["mp3", "m4a", "aac", "wav", "ogg", "flac", "mp4", "audio"]

    /// 根据文件魔数、MIME Type 或 URL 路径嗅探真实音频扩展名（默认回退 `mp3`）
    nonisolated static func sniffAudioFileExtension(
        data: Data,
        remoteUrl: URL? = nil,
        mimeType: String? = nil
    ) -> String {
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2]
            let b3 = data[data.startIndex + 3]

            // ID3 tag (MP3)
            if b0 == 0x49 && b1 == 0x44 && b2 == 0x33 { return "mp3" }
            // RIFF....WAVE (WAV)
            if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46,
               data.count >= 12,
               data[data.startIndex + 8] == 0x57,
               data[data.startIndex + 9] == 0x41,
               data[data.startIndex + 10] == 0x56,
               data[data.startIndex + 11] == 0x45 {
                return "wav"
            }
            // OggS
            if b0 == 0x4F && b1 == 0x67 && b2 == 0x67 && b3 == 0x53 { return "ogg" }
            // fLaC
            if b0 == 0x66 && b1 == 0x4C && b2 == 0x61 && b3 == 0x43 { return "flac" }
            // ISO BMFF / MP4 / M4A (`....ftyp`)
            if data.count >= 8,
               data[data.startIndex + 4] == 0x66,
               data[data.startIndex + 5] == 0x74,
               data[data.startIndex + 6] == 0x79,
               data[data.startIndex + 7] == 0x70 {
                return "m4a"
            }
            // ADTS AAC frame sync (0xFF 0xF1 or 0xFF 0xF9)
            if b0 == 0xFF && (b1 == 0xF1 || b1 == 0xF9) { return "aac" }
            // MPEG audio frame sync (MP3: 0xFF 0xFB / 0xF3 / 0xF2 / 0xFA / 0xE3)
            if b0 == 0xFF && (b1 & 0xE0) == 0xE0 { return "mp3" }
        }

        if let mime = mimeType?.lowercased() {
            if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
            if mime.contains("mp4") || mime.contains("m4a") { return "m4a" }
            if mime.contains("aac") { return "aac" }
            if mime.contains("wav") || mime.contains("wave") { return "wav" }
            if mime.contains("ogg") || mime.contains("opus") { return "ogg" }
            if mime.contains("flac") { return "flac" }
        }

        if let ext = remoteUrl?.pathExtension.lowercased(),
           ["mp3", "m4a", "aac", "wav", "ogg", "flac", "mp4"].contains(ext) {
            return ext
        }

        return "mp3"
    }

    // MARK: - 获取缓存音频（磁盘 → 下载）

    /// 获取已缓存的本地文件 URL（仅检查磁盘，不触发下载）
    func cachedFileUrl(bookUrl: String, chapterIndex: Int) -> URL? {
        let key = fileKey(bookUrl: bookUrl, chapterIndex: chapterIndex)
        guard let localUrl = existingLocalFileUrl(key: key) else {
            return nil
        }
        if isLikelyInvalidCachedAudioFile(at: localUrl) {
            try? fileManager.removeItem(at: localUrl)
            Logger.debug("[听书缓存] 发现无效缓存，已删除: 章节\(chapterIndex)")
            return nil
        }
        // 自动将历史 `.audio` 迁移为真实扩展名，避免 AVPlayer -11828
        if localUrl.pathExtension.lowercased() == "audio",
           let head = try? Data(contentsOf: localUrl, options: .mappedIfSafe) {
            let ext = Self.sniffAudioFileExtension(data: head.prefix(32))
            if let migrated = localFileUrl(key: key, ext: ext) {
                try? fileManager.removeItem(at: migrated)
                if (try? fileManager.moveItem(at: localUrl, to: migrated)) != nil {
                    return migrated
                }
            }
        }
        return localUrl
    }

    /// 获取音频文件本地 URL：优先磁盘缓存，否则经由 Cay `CayHttpExecutor` 下载并缓存
    func getCachedAudioFile(
        remoteUrl: URL,
        headers: [String: String] = [:],
        bookUrl: String,
        chapterIndex: Int,
        source: BookSource? = nil,
        book: Book? = nil,
        chapter: Chapter? = nil,
        rawRuleUrl: String? = nil
    ) async -> URL? {
        let key = fileKey(bookUrl: bookUrl, chapterIndex: chapterIndex)

        if let localUrl = cachedFileUrl(bookUrl: bookUrl, chapterIndex: chapterIndex) {
            Logger.debug("[听书缓存] 磁盘命中: 章节\(chapterIndex)")
            return localUrl
        }

        let taskKey = requestTaskKey(cacheKey: key, remoteUrl: remoteUrl, headers: headers)
        if let existing = activeTasks[taskKey] {
            return await existing.task.value
        }

        let taskId = UUID()
        let startEpoch = cacheEpoch
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            defer { Task { await self.removeActiveTask(taskKey: taskKey, id: taskId) } }
            return await self.downloadAndCache(
                remoteUrl: remoteUrl,
                headers: headers,
                key: key,
                source: source,
                book: book,
                chapter: chapter,
                rawRuleUrl: rawRuleUrl,
                expectedEpoch: startEpoch
            )
        }

        activeTasks[taskKey] = (taskId, task)
        return await task.value
    }

    /// 仅检查是否已缓存（不触发下载）
    func isCached(bookUrl: String, chapterIndex: Int) -> Bool {
        let key = fileKey(bookUrl: bookUrl, chapterIndex: chapterIndex)
        return existingLocalFileUrl(key: key) != nil
    }

    /// 返回指定书籍已缓存的章节索引集合
    func cachedChapterIndices(bookUrl: String) -> Set<Int> {
        guard let dir = bookDirectory(bookUrl: bookUrl) else { return [] }
        guard let files = try? fileManager.contentsOfDirectory(atPath: dir.path) else { return [] }
        var indices = Set<Int>()
        for file in files {
            guard file.hasPrefix("chapter_") else { continue }
            let url = URL(fileURLWithPath: file)
            let ext = url.pathExtension.lowercased()
            guard Self.supportedAudioExtensions.contains(ext) else { continue }
            let stem = url.deletingPathExtension().lastPathComponent
            if let idx = Int(stem.dropFirst(8)) {
                indices.insert(idx)
            }
        }
        return indices
    }

    // MARK: - 预下载

    /// 预下载音频文件到磁盘（后台静默，不阻塞播放）
    func predownload(
        remoteUrl: URL,
        headers: [String: String] = [:],
        bookUrl: String,
        chapterIndex: Int,
        source: BookSource? = nil,
        book: Book? = nil,
        chapter: Chapter? = nil,
        rawRuleUrl: String? = nil
    ) {
        let key = fileKey(bookUrl: bookUrl, chapterIndex: chapterIndex)
        if cachedFileUrl(bookUrl: bookUrl, chapterIndex: chapterIndex) != nil {
            return
        }
        let taskKey = requestTaskKey(cacheKey: key, remoteUrl: remoteUrl, headers: headers)
        if activeTasks[taskKey] != nil { return }

        let taskId = UUID()
        let startEpoch = cacheEpoch
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            defer { Task { await self.removeActiveTask(taskKey: taskKey, id: taskId) } }
            return await self.downloadAndCache(
                remoteUrl: remoteUrl,
                headers: headers,
                key: key,
                source: source,
                book: book,
                chapter: chapter,
                rawRuleUrl: rawRuleUrl,
                expectedEpoch: startEpoch
            )
        }
        activeTasks[taskKey] = (taskId, task)
    }

    /// 删除单个章节缓存文件（用于缓存文件损坏时清理）
    func removeCachedFile(bookUrl: String, chapterIndex: Int) {
        let key = fileKey(bookUrl: bookUrl, chapterIndex: chapterIndex)
        for ext in Self.supportedAudioExtensions {
            if let localUrl = localFileUrl(key: key, ext: ext), fileManager.fileExists(atPath: localUrl.path) {
                try? fileManager.removeItem(at: localUrl)
                Logger.debug("[听书缓存] 删除无效缓存: 章节\(chapterIndex).\(ext)")
            }
        }
    }

    // MARK: - 缓存清理

    /// 清除指定书籍的音频缓存
    func clearCache(bookUrl: String) {
        cacheEpoch &+= 1
        let hash = sha256Prefix(bookUrl)
        let matchingKeys = activeTasks.keys.filter { $0.hasPrefix("\(hash)/") || $0.contains(hash) }
        for k in matchingKeys {
            activeTasks.removeValue(forKey: k)?.task.cancel()
        }
        guard let dir = bookDirectory(bookUrl: bookUrl) else { return }
        diskQueue.enqueue(priority: .utility) {
            await BlockingIOExecutor.run {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        Logger.debug("[听书缓存] 清除书籍缓存: \(bookUrl.prefix(60))")
    }

    /// 清除全部音频缓存
    func clearAllCache() {
        cacheEpoch &+= 1
        let pending = activeTasks
        activeTasks.removeAll()
        for (_, entry) in pending {
            entry.task.cancel()
        }
        guard let dir = cacheDirectory else { return }
        diskQueue.enqueue(priority: .utility) {
            await BlockingIOExecutor.run {
                let fm = FileManager.default
                try? fm.removeItem(at: dir)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
        Logger.debug("[听书缓存] 清除全部缓存")
    }

    func cacheSize() async -> Int64 {
        guard let dir = cacheDirectory else { return 0 }
        await diskQueue.drain()
        return await BlockingIOExecutor.run {
            dir.directorySizeBytes()
        }
    }

    func formattedCacheSize() async -> String {
        await cacheSize().formattedByteSize
    }

    // MARK: - Private

    private func removeActiveTask(taskKey: String, id: UUID) {
        if activeTasks[taskKey]?.id == id {
            activeTasks.removeValue(forKey: taskKey)
        }
    }

    private func downloadAndCache(
        remoteUrl: URL,
        headers: [String: String],
        key: String,
        source: BookSource?,
        book: Book?,
        chapter: Chapter?,
        rawRuleUrl: String?,
        expectedEpoch: UInt64
    ) async -> URL? {
        guard let probeUrl = localFileUrl(key: key, ext: "mp3") else { return nil }

        let parentDir = probeUrl.deletingLastPathComponent()
        try? fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

        do {
            let data: Data
            let statusCode: Int
            let mimeType: String

            if let source {
                // 书源音频走 Cay 引擎二进制抓取：零 JSON / Base64 往返，直接拿音频字节。
                let ruleUrl = (rawRuleUrl?.isEmpty == false ? rawRuleUrl! : remoteUrl.absoluteString)
                let baseUrl = chapter?.baseUrl ?? chapter?.url ?? source.id
                data = try await CayFetchService.fetchResourceBinary(
                    source: source,
                    book: book,
                    chapter: chapter,
                    ruleUrl: ruleUrl,
                    baseUrl: baseUrl,
                    shouldDecodeImage: false,
                    isCover: false,
                    rejectTextContentType: true
                )
                statusCode = 200
                mimeType = ""
            } else {
                var request = URLRequest(url: remoteUrl)
                for (headerKey, headerValue) in headers {
                    request.setValue(headerValue, forHTTPHeaderField: headerKey)
                }
                let (fetchedData, response) = try await PlatformHTTP.sharedSession.data(for: request)
                let http = response as? HTTPURLResponse
                statusCode = http?.statusCode ?? 200
                mimeType = http?.mimeType?.lowercased() ?? ""
                data = fetchedData
            }

            if statusCode >= 400 {
                Logger.debug("[听书缓存] 下载失败 HTTP \(statusCode): \(remoteUrl.absoluteString.prefix(80))")
                return nil
            }
            if mimeType.hasPrefix("text/") || mimeType.contains("json") || mimeType.contains("html") {
                Logger.debug("[听书缓存] 响应类型不是音频: \(mimeType)")
                return nil
            }

            guard !data.isEmpty else {
                Logger.debug("[听书缓存] 下载数据为空: \(remoteUrl.absoluteString.prefix(80))")
                return nil
            }
            guard !isHlsOrHtmlErrorPayload(data) else {
                Logger.debug("[听书缓存] 响应为 HLS 清单或 HTML/JSON 错误体，跳过本地单文件缓存")
                return nil
            }

            let ext = Self.sniffAudioFileExtension(data: data, remoteUrl: remoteUrl, mimeType: mimeType)
            guard !Task.isCancelled, cacheEpoch == expectedEpoch,
                  let localUrl = localFileUrl(key: key, ext: ext) else { return nil }
            let writeOK = await BlockingIOExecutor.run { () -> Bool in
                do {
                    try FileManager.default.createDirectory(at: localUrl.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: localUrl, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }
            guard writeOK else { return nil }
            Logger.debug("[听书缓存] 缓存成功: \(key).\(ext), \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))")
            return localUrl
        } catch {
            if !Task.isCancelled {
                Logger.debug("[听书缓存] 下载失败: \(error.localizedDescription)")
            }
            return nil
        }
    }

    /// 书籍目录: AudioChapters/SHA256(bookUrl)前16位/
    private func bookDirectory(bookUrl: String) -> URL? {
        guard let dir = cacheDirectory else { return nil }
        let bookHash = sha256Prefix(bookUrl)
        return dir.appendingPathComponent(bookHash, isDirectory: true)
    }

    /// 文件 key: bookHash/chapter_INDEX
    private func fileKey(bookUrl: String, chapterIndex: Int) -> String {
        let bookHash = sha256Prefix(bookUrl)
        return "\(bookHash)/chapter_\(chapterIndex)"
    }

    /// 本地文件 URL
    private func localFileUrl(key: String, ext: String) -> URL? {
        guard let dir = cacheDirectory else { return nil }
        return dir.appendingPathComponent("\(key).\(ext)")
    }

    private func existingLocalFileUrl(key: String) -> URL? {
        for ext in Self.supportedAudioExtensions {
            if let url = localFileUrl(key: key, ext: ext), fileManager.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private nonisolated func sha256Prefix(_ input: String) -> String {
        input.sha256Hex(prefixBytes: 16)
    }

    private func requestTaskKey(cacheKey: String, remoteUrl: URL, headers: [String: String]) -> String {
        let normalizedHeaders = headers
            .sorted { lhs, rhs in
                lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .map { "\($0.key.lowercased())=\($0.value)" }
            .joined(separator: "&")
        return "\(cacheKey)_\(remoteUrl.absoluteString)_\(sha256Prefix(normalizedHeaders))"
    }

    private func isLikelyInvalidCachedAudioFile(at url: URL) -> Bool {
        // 文件太小不可能是有效音频（< 1KB）
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64, size < 1024 {
            Logger.debug("[听书缓存] 文件过小(\(size)字节)，判定无效")
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let sample = (try? handle.read(upToCount: 256)) ?? Data()
        return isHlsOrHtmlErrorPayload(sample)
    }

    /// Disk single-file audio cache cannot play HLS `.m3u8` manifests (`#EXTM3U`) or HTML/JSON error bodies directly;
    /// HTTP status & Content-Type validation are already enforced by JVM `fetchResourceBinary(rejectTextContentType: true)`.
    private func isHlsOrHtmlErrorPayload(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        let sample = data.prefix(256)
        guard let text = String(data: sample, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !text.isEmpty else {
            return false
        }
        return text.hasPrefix("#extm3u")
            || text.hasPrefix("<!doctype")
            || text.hasPrefix("<html")
    }
}
