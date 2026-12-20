import Foundation
import CryptoKit

// MARK: - WebDAV 客户端
//
// 基于 URLSession 的最小 WebDAV 实现，供备份/恢复使用。
// 复用 TrustAllCertsDelegate 以兼容自签名证书的私有部署（如群晖/可道云）。
// 所有异步接口使用 Swift 6.3 `@concurrent`，文件 I/O 路由至 `BlockingIOExecutor`，绝不占用 `@MainActor`。

nonisolated final class WebDAVClient: NSObject, @unchecked Sendable {

    // MARK: - 错误

    enum WebDAVError: LocalizedError {
        case invalidURL
        case unauthorized
        case httpStatus(Int)
        case notReachable(String)

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "WebDAV 地址无效"
            case .unauthorized: return "用户名或密码错误"
            case .httpStatus(let code): return "WebDAV 服务器返回错误（HTTP \(code)）"
            case .notReachable(let msg): return "无法连接 WebDAV 服务器：\(msg)"
            }
        }
    }

    /// 远端一个条目（来自 PROPFIND）
    struct RemoteEntry: Sendable {
        /// 相对 root 的路径（目录以 "/" 结尾），如 "themes/" 或 "manifest.json"
        let relativePath: String
        let isDirectory: Bool
        let size: Int64
    }

    // MARK: - 配置

    private let config: WebDAVConfig
    private let rootURL: URL
    private var session: URLSession { PlatformHTTP.sharedSession }

    /// - Throws: WebDAVError.invalidURL 当 config 无法解析出根 URL
    init(config: WebDAVConfig) throws {
        guard let root = config.remoteRootURL else { throw WebDAVError.invalidURL }
        self.config = config
        self.rootURL = root
        super.init()
    }
}

// MARK: - 请求构建

nonisolated private extension WebDAVClient {
    var authHeader: String {
        let raw = "\(config.username):\(config.password)"
        let b64 = Data(raw.utf8).base64EncodedString()
        return "Basic \(b64)"
    }

    func makeRequest(url: URL, method: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !config.username.isEmpty || !config.password.isEmpty {
            req.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        return req
    }

    /// 远端某相对路径对应的绝对 URL（保持目录尾随 "/"）
    func absoluteURL(for relativePath: String) -> URL {
        if relativePath.isEmpty { return rootURL }
        let isDir = relativePath.hasSuffix("/")
        return rootURL.appendingPathComponent(relativePath, isDirectory: isDir)
    }

    /// 执行请求并校验状态码（2xx 通过，401/403 视为鉴权失败）
    @discardableResult
    func perform(_ request: URLRequest, acceptableExtra: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WebDAVError.notReachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.notReachable("无效响应")
        }
        if (200...299).contains(http.statusCode) || acceptableExtra.contains(http.statusCode) {
            return (data, http)
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw WebDAVError.unauthorized
        }
        throw WebDAVError.httpStatus(http.statusCode)
    }
}

// MARK: - 目录操作

nonisolated extension WebDAVClient {
    /// 测试连接：对根目录发 PROPFIND（Depth:0），必要时尝试创建目录
    @concurrent
    func testConnection() async throws {
        // 先确保根目录可达/可建
        try await ensureDirectoryExists()
    }

    /// 确保备份根目录存在（逐级 MKCOL）。根 URL 之外的父级路径假定已由服务器提供。
    @concurrent
    func ensureDirectoryExists() async throws {
        // PROPFIND Depth:0 探测是否存在
        if await directoryExists(rootURL) { return }

        // 逐级创建从 config.url 到 rootURL 之间的目录段
        let dirSegments = config.directory
            .trimmingCharacters(in: CharacterSet(charactersIn: " /"))
            .split(separator: "/")
            .map(String.init)
        guard !dirSegments.isEmpty else {
            // 没有子目录：根 URL 本身应已存在，探测失败则报错
            throw WebDAVError.notReachable("备份目录不存在且无法创建")
        }
        guard var cursor = URL(string: config.url.trimmingCharacters(in: .whitespaces)) else {
            throw WebDAVError.invalidURL
        }
        for seg in dirSegments {
            cursor = cursor.appendingPathComponent(seg, isDirectory: true)
            try await mkcol(cursor)
        }
    }

    /// PROPFIND Depth:0 判断某 URL 是否为已存在的可访问资源
    private func directoryExists(_ url: URL) async -> Bool {
        var req = makeRequest(url: url, method: "PROPFIND")
        req.setValue("0", forHTTPHeaderField: "Depth")
        req.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        guard let (_, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return (200...299).contains(http.statusCode) || http.statusCode == 207
    }

    /// MKCOL 创建集合；目录已存在（405）视为成功
    private func mkcol(_ url: URL) async throws {
        let req = makeRequest(url: url, method: "MKCOL")
        // 405 Method Not Allowed = 目录已存在；409 = 父目录缺失（上一级应已创建）
        try await perform(req, acceptableExtra: [405, 301, 302])
    }
}

// MARK: - 远端清单（PROPFIND）

nonisolated extension WebDAVClient {
    /// 列举 root 下整棵树。优先 Depth:infinity，被拒时回退到逐目录 Depth:1。
    /// 返回相对 root 的条目（不含 root 自身）。
    @concurrent
    func listTree() async throws -> [RemoteEntry] {
        if let entries = try? await propfind(url: rootURL, depth: "infinity"), !entries.isEmpty {
            return entries
        }
        // 回退：递归 Depth:1
        var result: [RemoteEntry] = []
        var pendingDirs: [String] = [""]   // 相对路径，"" 表示 root
        var visited = Set<String>()
        while let rel = pendingDirs.popLast() {
            if visited.contains(rel) { continue }
            visited.insert(rel)
            let url = absoluteURL(for: rel)
            let entries = (try? await propfind(url: url, depth: "1")) ?? []
            for e in entries where e.relativePath != rel {
                result.append(e)
                if e.isDirectory { pendingDirs.append(e.relativePath) }
            }
        }
        return result
    }

    /// 对单个 URL 发 PROPFIND，解析出相对 root 的条目
    private func propfind(url: URL, depth: String) async throws -> [RemoteEntry] {
        var req = makeRequest(url: url, method: "PROPFIND")
        req.setValue(depth, forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/></d:prop></d:propfind>
        """.utf8)

        let (data, _) = try await perform(req, acceptableExtra: [207])
        return parsePropfind(data)
    }

    /// 解析 PROPFIND 的 multistatus XML，提取每个 response 的 href / 是否目录 / 大小，
    /// 并换算成相对 rootURL 的路径。
    private func parsePropfind(_ data: Data) -> [RemoteEntry] {
        let parser = PropfindParser()
        let items = parser.parse(data)

        let rootPath = normalizedPath(rootURL.path)
        var result: [RemoteEntry] = []
        for item in items {
            // href 可能是完整 URL 或绝对路径，统一取 path 并解码
            let hrefPath = normalizedPath(
                URL(string: item.href)?.path
                    ?? item.href.removingPercentEncoding
                    ?? item.href
            )
            guard hrefPath.hasPrefix(rootPath) else { continue }
            var rel = String(hrefPath.dropFirst(rootPath.count))
            rel = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if rel.isEmpty { continue }   // root 自身
            if item.isDirectory { rel += "/" }
            result.append(RemoteEntry(relativePath: rel, isDirectory: item.isDirectory, size: item.size))
        }
        return result
    }

    /// 去掉末尾斜杠、做百分号解码，便于前缀比较
    private func normalizedPath(_ path: String) -> String {
        let decoded = path.removingPercentEncoding ?? path
        var p = decoded
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

// MARK: - PROPFIND XML 解析器

nonisolated private final class PropfindParser: NSObject, XMLParserDelegate {
    struct Item { var href: String; var isDirectory: Bool; var size: Int64 }

    private var items: [Item] = []
    private var currentHref = ""
    private var currentSize: Int64 = 0
    private var currentIsDir = false
    private var elementBuffer = ""
    private var insideResponse = false

    func parse(_ data: Data) -> [Item] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.parse()
        return items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        let name = elementName.lowercased()
        elementBuffer = ""
        switch name {
        case "response":
            insideResponse = true
            currentHref = ""
            currentSize = 0
            currentIsDir = false
        case "collection":
            if insideResponse { currentIsDir = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        elementBuffer += string
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        let text = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href":
            if insideResponse, currentHref.isEmpty { currentHref = text }
        case "getcontentlength":
            if let n = Int64(text) { currentSize = n }
        case "response":
            if !currentHref.isEmpty {
                items.append(Item(href: currentHref, isDirectory: currentIsDir, size: currentSize))
            }
            insideResponse = false
        default:
            break
        }
        elementBuffer = ""
    }
}

// MARK: - 上传 / 下载

nonisolated extension WebDAVClient {
    /// 上传单个本地文件到远端相对路径（PUT）
    @concurrent
    func upload(localFile: URL, to relativePath: String) async throws {
        let url = absoluteURL(for: relativePath)
        var req = makeRequest(url: url, method: "PUT")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.upload(for: req, fromFile: localFile)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WebDAVError.notReachable(error.localizedDescription)
        }
        _ = data
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.notReachable("无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw WebDAVError.unauthorized }
            throw WebDAVError.httpStatus(http.statusCode)
        }
    }

    /// 下载远端相对路径文件到本地 URL（GET）
    @concurrent
    func download(relativePath: String, to localFile: URL) async throws {
        let url = absoluteURL(for: relativePath)
        let req = makeRequest(url: url, method: "GET")
        let (tempURL, response): (URL, URLResponse)
        do {
            (tempURL, response) = try await session.download(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WebDAVError.notReachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw WebDAVError.notReachable("无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 { throw WebDAVError.unauthorized }
            throw WebDAVError.httpStatus(http.statusCode)
        }
        try await BlockingIOExecutor.run {
            let fm = FileManager.default
            try? fm.removeItem(at: localFile)
            try fm.createDirectory(at: localFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: tempURL, to: localFile)
        }
    }

    /// 仅下载远端某个文件并返回其内容（用于读取 manifest.json 预览）
    @concurrent
    func fetchData(relativePath: String) async throws -> Data {
        let url = absoluteURL(for: relativePath)
        let req = makeRequest(url: url, method: "GET")
        let (data, _) = try await perform(req)
        return data
    }
}

// MARK: - 增量同步（本地数据树 ⇄ 远端）

nonisolated extension WebDAVClient {
    /// 同步/下载进度：当前序号、总数、当前文件名（相对路径）
    typealias ProgressHandler = @Sendable (_ current: Int, _ total: Int, _ fileName: String) -> Void

    /// 把本地数据树 `localRoot` 增量上传到远端 root。
    /// 用「本地同步状态缓存」判断变化：仅上传签名（小文件用内容哈希、大文件用大小）
    /// 与上次成功上传不同、或远端缺失的文件。不删除远端多余文件（首版策略）。
    /// - Parameter progress: 每开始上传一个文件前回调（current/total/文件名）。
    @concurrent
    func syncDirectory(from localRoot: URL, progress: ProgressHandler? = nil) async throws {
        try await BlockingIOExecutor.runAsync {
            try await self.syncDirectoryOffMain(from: localRoot, progress: progress)
        }
    }

    private func syncDirectoryOffMain(from localRoot: URL, progress: ProgressHandler? = nil) async throws {
        try await ensureDirectoryExists()

        // 1. 拉取远端清单：建立已存在文件签名 + 已存在目录集合。
        //    远端清单仅用于「远端确实存在且大小一致」时跳过；拿不到清单不影响本地缓存判断。
        let remoteEntries = (try? await listTree()) ?? []
        var remoteSizes: [String: Int64] = [:]
        var existingDirs = Set<String>()
        for e in remoteEntries {
            if e.isDirectory {
                existingDirs.insert(e.relativePath)
            } else {
                remoteSizes[e.relativePath] = e.size
            }
        }

        // 2. 枚举本地文件 + 读取本地同步状态缓存
        let localFiles = enumerateLocalFiles(under: localRoot)
        var syncState = loadSyncState()

        // 3. 先创建缺失的目录（按层级从浅到深，复用清单结果避免逐目录 PROPFIND）
        let neededDirs = Set(localFiles.map { dirComponents(of: $0.relativePath) }.flatMap { $0 })
        for dir in neededDirs.sorted(by: { $0.count < $1.count }) where !existingDirs.contains(dir) {
            try await mkcol(absoluteURL(for: dir))
            existingDirs.insert(dir)
        }

        // 4. 计算每个文件的签名，决定是否需要上传。
        //    判断优先级：
        //    a) 本地缓存命中（签名一致）→ 跳过。这是主依据：我们确实成功上传过该内容，
        //       且不受远端清单路径匹配（中文/百分号编码）是否可靠的影响 → 断点续传也靠它。
        //    b) 无缓存但远端已存在且大小一致 → 跳过（换设备后本地无缓存的补充判断）。
        //    c) 其余 → 上传。
        struct PendingUpload { let file: LocalFile; let signature: String }
        var pending: [PendingUpload] = []
        for file in localFiles {
            let signature = fileSignature(file)
            if syncState[file.relativePath] == signature {
                continue   // a) 缓存命中
            }
            if syncState[file.relativePath] == nil, remoteSizes[file.relativePath] == file.size {
                // b) 无缓存但远端大小一致：视为已同步，顺手补写缓存避免下次再判断
                syncState[file.relativePath] = signature
                continue
            }
            pending.append(PendingUpload(file: file, signature: signature))
        }
        // 把 b) 补写的缓存落盘
        saveSyncState(syncState)

        // 5. 逐个上传并报告进度；每成功一个就更新缓存（中断也能保留已传进度，再次备份从断点继续）
        let total = pending.count
        for (index, item) in pending.enumerated() {
            progress?(index + 1, total, item.file.relativePath)
            try await upload(localFile: item.file.url, to: item.file.relativePath)
            syncState[item.file.relativePath] = item.signature
            saveSyncState(syncState)
        }
    }

    /// 递归下载远端整棵树到本地 `destRoot`
    @concurrent
    func downloadTree(to destRoot: URL, progress: ProgressHandler? = nil) async throws {
        try await BlockingIOExecutor.runAsync {
            try await self.downloadTreeOffMain(to: destRoot, progress: progress)
        }
    }

    private func downloadTreeOffMain(to destRoot: URL, progress: ProgressHandler? = nil) async throws {
        let entries = try await listTree()
        let fm = FileManager.default
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        // 先建目录
        for e in entries where e.isDirectory {
            let local = destRoot.appendingPathComponent(e.relativePath, isDirectory: true)
            try? fm.createDirectory(at: local, withIntermediateDirectories: true)
        }
        // 再下文件
        let files = entries.filter { !$0.isDirectory }
        let total = files.count
        for (index, e) in files.enumerated() {
            progress?(index + 1, total, e.relativePath)
            let local = destRoot.appendingPathComponent(e.relativePath)
            try await download(relativePath: e.relativePath, to: local)
        }
    }

    // MARK: 本地枚举辅助

    fileprivate struct LocalFile { let url: URL; let relativePath: String; let size: Int64 }

    private func enumerateLocalFiles(under root: URL) -> [LocalFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var result: [LocalFile] = []
        let rootPathLen = root.standardizedFileURL.path.count
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: Set(keys))
            if vals?.isDirectory == true { continue }
            let full = url.standardizedFileURL.path
            guard full.count > rootPathLen else { continue }
            var rel = String(full.dropFirst(rootPathLen))
            rel = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let size = Int64(vals?.fileSize ?? 0)
            result.append(LocalFile(url: url, relativePath: rel, size: size))
        }
        return result
    }

    /// 给定相对文件路径，返回其所有祖先目录的相对路径（带尾随 "/"）
    private func dirComponents(of relativePath: String) -> [String] {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return [] }
        var dirs: [String] = []
        var acc = ""
        for p in parts.dropLast() {
            acc += p + "/"
            dirs.append(acc)
        }
        return dirs
    }

    // MARK: 文件签名与同步状态缓存

    /// 小文件（< 阈值）用内容 SHA256 作签名（能识别同大小内容变更）；
    /// 大文件用「大小」作签名（哈希成本高，且书籍内容变化大小几乎必变）。
    private static let hashThreshold: Int64 = 2 * 1024 * 1024   // 2MB

    fileprivate func fileSignature(_ file: LocalFile) -> String {
        if file.size <= Self.hashThreshold, let data = try? Data(contentsOf: file.url) {
            let digest = SHA256.hash(data: data)
            return "h:" + digest.map { String(format: "%02x", $0) }.joined()
        }
        return "s:\(file.size)"
    }

    /// 同步状态缓存文件：Application Support/WebDAVSync/<configId>.json
    private var syncStateURL: URL {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebDAVSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(config.id.uuidString).json")
    }

    /// 相对路径 -> 上次上传成功时的签名
    private func loadSyncState() -> [String: String] {
        guard let data = try? Data(contentsOf: syncStateURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func saveSyncState(_ state: [String: String]) {
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: syncStateURL, options: .atomic)
        }
    }

    /// 删除某配置的同步状态缓存（配置删除时调用，避免残留）
    nonisolated static func clearSyncState(for configId: UUID) {
        let url = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WebDAVSync", isDirectory: true)
            .appendingPathComponent("\(configId.uuidString).json")
        try? FileManager.default.removeItem(at: url)
    }
}


