import Foundation
import UniformTypeIdentifiers
import WebKit

struct ChapterTitleAsset: Codable, Identifiable, Equatable {
    let id: String
    let fileName: String
    let mimeType: String
    let byteCount: Int
    let createdAt: Date

    var urlString: String {
        "cay-title-asset://\(id)"
    }
}

struct ChapterTitlePackagedAsset: Codable, Equatable {
    let id: String
    let fileName: String
    let mimeType: String
    let data: Data
}

enum ChapterTitleAssetError: LocalizedError {
    case invalidImage
    case missingAsset(String)
    case unreadableAsset(String)
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "请选择有效的图片文件。"
        case .missingAsset(let id):
            return "样式引用的图片资源不存在：\(id)"
        case .unreadableAsset(let id):
            return "无法读取图片资源：\(id)"
        case .writeFailed:
            return "保存图片资源失败。"
        }
    }
}

final class ChapterTitleAssetManager {
    static let shared = ChapterTitleAssetManager()

    static let assetScheme = "cay-title-asset"

    private let fileManager: FileManager
    let assetDirectory: URL

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        assetDirectory = appSupport.appendingPathComponent("ChapterTitleAssets", isDirectory: true)
        try? fileManager.createDirectory(at: assetDirectory, withIntermediateDirectories: true)
    }

    func importImage(from sourceURL: URL) throws -> ChapterTitleAsset {
        let data = try Data(contentsOf: sourceURL)
        return try importImage(
            data: data,
            preferredFilename: sourceURL.lastPathComponent,
            contentTypeHint: contentType(for: sourceURL, data: data)
        )
    }

    func importImage(data: Data, preferredFilename: String? = nil, contentTypeHint: UTType? = nil) throws -> ChapterTitleAsset {
        let type = contentType(
            data: data,
            preferredFilename: preferredFilename,
            contentTypeHint: contentTypeHint
        )
        guard !data.isEmpty, type.conforms(to: .image) else {
            throw ChapterTitleAssetError.invalidImage
        }

        let fileExtension = preferredFilename.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        let ext = normalizedExtension(
            type.preferredFilenameExtension ?? fileExtension,
            fallback: "png"
        )
        let id = makeAssetID()
        let fileName = "\(id).\(ext)"
        let destination = assetDirectory.appendingPathComponent(fileName)

        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw ChapterTitleAssetError.writeFailed
        }

        return ChapterTitleAsset(
            id: id,
            fileName: fileName,
            mimeType: type.preferredMIMEType ?? "image/\(ext)",
            byteCount: data.count,
            createdAt: (try? destination.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        )
    }

    func importPackagedAsset(_ packaged: ChapterTitlePackagedAsset) throws -> ChapterTitleAsset {
        guard !packaged.data.isEmpty else {
            throw ChapterTitleAssetError.invalidImage
        }

        let ext = normalizedExtension(
            URL(fileURLWithPath: packaged.fileName).pathExtension,
            fallback: mimeExtension(packaged.mimeType) ?? "png"
        )
        let id = makeAssetID()
        let fileName = "\(id).\(ext)"
        let destination = assetDirectory.appendingPathComponent(fileName)

        do {
            try packaged.data.write(to: destination, options: .atomic)
        } catch {
            throw ChapterTitleAssetError.writeFailed
        }

        return ChapterTitleAsset(
            id: id,
            fileName: fileName,
            mimeType: packaged.mimeType,
            byteCount: packaged.data.count,
            createdAt: Date()
        )
    }

    func listAssets() -> [ChapterTitleAsset] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: assetDirectory,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.compactMap(asset(from:)).sorted { $0.createdAt > $1.createdAt }
    }

    func listAssets(ids: [String]) -> [ChapterTitleAsset] {
        let requested = Set(ids)
        return listAssets().filter { requested.contains($0.id) }
    }

    func localURL(for id: String) -> URL? {
        guard isSafeAssetID(id) else { return nil }
        if let exact = try? fileManager.contentsOfDirectory(
            at: assetDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ).first(where: { $0.deletingPathExtension().lastPathComponent == id }) {
            return exact
        }
        return nil
    }

    func assetExists(id: String) -> Bool {
        guard let url = localURL(for: id) else { return false }
        return fileManager.fileExists(atPath: url.path)
    }

    func packagedAsset(for id: String) throws -> ChapterTitlePackagedAsset {
        guard let url = localURL(for: id) else {
            throw ChapterTitleAssetError.missingAsset(id)
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            throw ChapterTitleAssetError.unreadableAsset(id)
        }
        let asset = asset(from: url)
        return ChapterTitlePackagedAsset(
            id: id,
            fileName: url.lastPathComponent,
            mimeType: asset?.mimeType ?? contentType(for: url, data: data).preferredMIMEType ?? "application/octet-stream",
            data: data
        )
    }

    func validateAssetReferences(_ ids: [String]) -> [String] {
        Array(Set(ids)).sorted().filter { !assetExists(id: $0) }
    }

    func removeAssets(ids: Set<String>) {
        for id in ids {
            guard let url = localURL(for: id) else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    static func assetURLString(for id: String) -> String {
        "\(assetScheme)://\(id)"
    }

    static func extractAssetIDs(from text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let pattern = #"\bcay-title-asset://([A-Za-z0-9._-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        let ids = regex.matches(in: text, range: nsRange).compactMap { match -> String? in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: text) else {
                return nil
            }
            return String(text[range])
        }
        return Array(Set(ids)).sorted()
    }

    static func extractAssetIDs(from texts: [String]) -> [String] {
        Array(Set(texts.flatMap { extractAssetIDs(from: $0) })).sorted()
    }

    static func rewriteAssetIDs(in text: String, idMap: [String: String]) -> String {
        guard !text.isEmpty, !idMap.isEmpty else { return text }
        var rewritten = text
        for (oldID, newID) in idMap {
            rewritten = rewritten.replacingOccurrences(
                of: assetURLString(for: oldID),
                with: assetURLString(for: newID)
            )
            rewritten = rewritten.replacingOccurrences(
                of: #""assetId":"\#(oldID)""#,
                with: #""assetId":"\#(newID)""#
            )
            rewritten = rewritten.replacingOccurrences(
                of: #""id":"\#(oldID)""#,
                with: #""id":"\#(newID)""#
            )
        }
        return rewritten
    }

    private func makeAssetID() -> String {
        "asset-\(UUID().uuidString.lowercased())"
    }

    private func isSafeAssetID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil
    }

    private func asset(from url: URL) -> ChapterTitleAsset? {
        let id = url.deletingPathExtension().lastPathComponent
        guard isSafeAssetID(id) else { return nil }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey, .contentTypeKey])
        let dataType = values?.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        return ChapterTitleAsset(
            id: id,
            fileName: url.lastPathComponent,
            mimeType: dataType.preferredMIMEType ?? mimeExtension(url.pathExtension).map { "image/\($0)" } ?? "application/octet-stream",
            byteCount: values?.fileSize ?? 0,
            createdAt: values?.creationDate ?? Date.distantPast
        )
    }

    private func contentType(for url: URL, data: Data) -> UTType {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return type
        }
        return contentType(data: data, preferredFilename: url.lastPathComponent)
    }

    private func contentType(data: Data, preferredFilename: String?, contentTypeHint: UTType? = nil) -> UTType {
        if let contentTypeHint, contentTypeHint.conforms(to: .image) {
            return contentTypeHint
        }
        let fileExtension = preferredFilename.map { URL(fileURLWithPath: $0).pathExtension } ?? ""
        if let type = UTType(filenameExtension: fileExtension), type.conforms(to: .image) {
            return type
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if data.starts(with: [0x47, 0x49, 0x46]) { return .gif }
        if data.starts(with: [0x52, 0x49, 0x46, 0x46]) { return .webP }
        return .data
    }

    private func isSupportedImage(data: Data, url: URL) -> Bool {
        let type = contentType(for: url, data: data)
        return type.conforms(to: .image)
    }

    private func normalizedExtension(_ ext: String, fallback: String) -> String {
        let candidate = ext.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return candidate.isEmpty ? fallback : candidate
    }

    private func mimeExtension(_ mimeType: String) -> String? {
        switch mimeType.lowercased() {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        default: return nil
        }
    }
}

final class ChapterTitleAssetURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let assetManager: ChapterTitleAssetManager

    init(assetManager: ChapterTitleAssetManager = .shared) {
        self.assetManager = assetManager
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme == ChapterTitleAssetManager.assetScheme,
              let id = url.host ?? url.pathComponents.last,
              let localURL = assetManager.localURL(for: id),
              let data = try? Data(contentsOf: localURL) else {
            urlSchemeTask.didFailWithError(ChapterTitleAssetError.invalidImage)
            return
        }

        let mimeType = (try? localURL.resourceValues(forKeys: [.contentTypeKey]).contentType?.preferredMIMEType)
            ?? UTType(filenameExtension: localURL.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        let response = URLResponse(
            url: url,
            mimeType: mimeType,
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
