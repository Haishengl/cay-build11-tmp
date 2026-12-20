import Foundation
import UniformTypeIdentifiers

struct HighlightImportSummary: Equatable {
    var styleCount = 0
    var ruleCount = 0
    var snippetCount = 0
    /// 因含脚本而导入为未启用的条目数
    var disabledScriptCount = 0
}

/// `.ctm` 加密包（v4）：解密后 zip 内含 manifest.json（样式、规则、正文片段）与 assets/。
/// CSS 中通过 `cay-title-asset://<id>` 引用的图片一并打包，导入时重新分配 id。
private struct HighlightPackage: Codable {
    static let currentVersion = 4

    var version: Int
    var exportedAt: Date
    var library: HighlightLibrary
    var assets: [HighlightPackageAsset]
}

private struct HighlightPackageAsset: Codable {
    let id: String
    let fileName: String
    let mimeType: String
}

enum HighlightRuleFileService {
    enum FileError: LocalizedError {
        case invalidFormat
        case invalidArchive
        case unsupportedVersion(Int)
        case empty

        var errorDescription: String? {
            switch self {
            case .invalidFormat: "文件格式无效"
            case .invalidArchive: "无效的高亮样式包"
            case .unsupportedVersion(let version): "不支持的样式包版本（v\(version)），请用新版重新导出"
            case .empty: "文件里没有样式、规则或正文片段"
            }
        }
    }

    // MARK: - 导出

    static func exportFile(library: HighlightLibrary, suggestedFileName: String? = nil) throws -> URL {
        var library = library
        library.rules = library.rules.filter { !$0.pattern.isEmpty }
        guard !library.styles.isEmpty || !library.rules.isEmpty || !library.snippets.isEmpty else { throw FileError.empty }

        let fm = FileManager.default
        let workingDir = fm.temporaryDirectory.appendingPathComponent("highlight_export_\(UUID().uuidString)", isDirectory: true)
        let packageName = sanitizedFileName(suggestedFileName ?? "高亮样式")
        let packageDir = workingDir.appendingPathComponent(packageName, isDirectory: true)
        let zipURL = workingDir.appendingPathComponent(packageName).appendingPathExtension("zip")
        try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

        var assets: [HighlightPackageAsset] = []
        let assetIDs = ChapterTitleAssetManager.extractAssetIDs(from: library.styles.map(\.css) + library.snippets.map(\.css))
        if !assetIDs.isEmpty {
            let assetsDir = packageDir.appendingPathComponent("assets", isDirectory: true)
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            for id in assetIDs {
                let packaged = try ChapterTitleAssetManager.shared.packagedAsset(for: id)
                try packaged.data.write(to: assetsDir.appendingPathComponent(packaged.fileName))
                assets.append(HighlightPackageAsset(id: id, fileName: packaged.fileName, mimeType: packaged.mimeType))
            }
        }

        let package = HighlightPackage(version: HighlightPackage.currentVersion, exportedAt: Date(), library: library, assets: assets)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(package).write(to: packageDir.appendingPathComponent("manifest.json"))
        try ZipUtility.createZip(from: packageDir, to: zipURL)
        return try CaySecureContainer.encryptFile(at: zipURL, kind: .highlight)
    }

    // MARK: - 导入

    static func containsScripts(at url: URL) throws -> Bool {
        try withExtractedPackage(at: url) { package, _ in
            let library = package.library
            return library.rules.contains(where: \.hasScript)
                || library.styles.contains(where: \.hasScript)
                || library.snippets.contains(where: \.hasScript)
        }
    }

    /// 同 id 的样式/规则会被覆盖（内置的也一样），其余追加。
    /// - Parameter enableScripts: 为 false 时，含脚本的条目导入为未启用（例如从外部直接打开文件，没有确认环节）。
    @MainActor
    static func importFile(
        from url: URL,
        settings: ReadingSettings = .shared,
        enableScripts: Bool = true
    ) throws -> HighlightImportSummary {
        var incoming = try withExtractedPackage(at: url) { package, packageDir in
            var library = package.library
            let idMap = try importAssets(package.assets, from: packageDir)
            if !idMap.isEmpty {
                for index in library.styles.indices {
                    library.styles[index].css = ChapterTitleAssetManager.rewriteAssetIDs(in: library.styles[index].css, idMap: idMap)
                }
                for index in library.snippets.indices {
                    library.snippets[index].css = ChapterTitleAssetManager.rewriteAssetIDs(in: library.snippets[index].css, idMap: idMap)
                }
            }
            return library
        }

        var summary = HighlightImportSummary()
        if !enableScripts {
            for index in incoming.rules.indices where incoming.rules[index].hasScript && incoming.rules[index].enabled {
                incoming.rules[index].enabled = false
                summary.disabledScriptCount += 1
            }
            for index in incoming.styles.indices where incoming.styles[index].hasScript && incoming.styles[index].enabled {
                incoming.styles[index].enabled = false
                summary.disabledScriptCount += 1
            }
            for index in incoming.snippets.indices where incoming.snippets[index].hasScript && incoming.snippets[index].enabled {
                incoming.snippets[index].enabled = false
                summary.disabledScriptCount += 1
            }
        }

        var library = settings.highlightLibrary
        for rule in incoming.rules where HighlightRuleValidator.regexError(pattern: rule.pattern, flags: rule.flags) == nil {
            if let index = library.rules.firstIndex(where: { $0.id == rule.id }) {
                library.rules[index] = rule
            } else {
                library.rules.append(rule)
            }
            summary.ruleCount += 1
        }
        let knownRuleIDs = Set(library.rules.map(\.id))
        for var style in incoming.styles {
            style.ruleIDs = style.ruleIDs.filter(knownRuleIDs.contains)
            library.upsert(style)
            summary.styleCount += 1
        }
        for snippet in incoming.snippets {
            library.upsert(snippet)
            summary.snippetCount += 1
        }
        guard summary.styleCount + summary.ruleCount + summary.snippetCount > 0 else { throw FileError.empty }
        // 一次性写回，只触发一次重新分页
        settings.highlightLibrary = library.mergedWithBuiltins()
        return summary
    }

    static func importMessage(_ summary: HighlightImportSummary) -> String {
        var parts: [String] = []
        if summary.styleCount > 0 { parts.append("\(summary.styleCount) 个样式") }
        if summary.ruleCount > 0 { parts.append("\(summary.ruleCount) 条规则") }
        if summary.snippetCount > 0 { parts.append("\(summary.snippetCount) 个正文片段") }
        var message = "已导入" + parts.joined(separator: "、")
        if summary.disabledScriptCount > 0 {
            message += "。其中 \(summary.disabledScriptCount) 项含 JS，已设为未启用，确认后可在高亮样式中开启"
        }
        return message
    }

    private static func withExtractedPackage<T>(at url: URL, _ body: (HighlightPackage, URL) throws -> T) throws -> T {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let decryptedZip: URL
        do {
            decryptedZip = try CaySecureContainer.decryptFile(at: url, kind: .highlight, pathExtension: "zip")
        } catch {
            throw FileError.invalidArchive
        }
        defer { try? fm.removeItem(at: decryptedZip) }
        let tempDir = fm.temporaryDirectory.appendingPathComponent("highlight_import_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        do {
            try ZipUtility.extractZip(from: decryptedZip, to: tempDir)
        } catch {
            throw FileError.invalidArchive
        }
        let packageDir = try locatePackageDirectory(in: tempDir)
        let data = try Data(contentsOf: packageDir.appendingPathComponent("manifest.json"))
        return try body(try decodePackage(from: data), packageDir)
    }

    private static func decodePackage(from data: Data) throws -> HighlightPackage {
        struct VersionProbe: Decodable { let version: Int? }
        let version = (try? JSONDecoder().decode(VersionProbe.self, from: data))?.version ?? 1
        guard version == HighlightPackage.currentVersion else { throw FileError.unsupportedVersion(version) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(HighlightPackage.self, from: data)
        } catch {
            throw FileError.invalidFormat
        }
    }

    private static func locatePackageDirectory(in tempDir: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: tempDir.appendingPathComponent("manifest.json").path) { return tempDir }
        let contents = try fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: [.isDirectoryKey])
        if let subdir = contents.first(where: {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
        }) {
            return subdir
        }
        throw FileError.invalidArchive
    }

    /// 导入包内图片，返回 旧 id → 新 id
    private static func importAssets(_ assets: [HighlightPackageAsset], from packageDir: URL) throws -> [String: String] {
        var idMap: [String: String] = [:]
        for reference in assets {
            let fileURL = packageDir.appendingPathComponent("assets", isDirectory: true).appendingPathComponent(reference.fileName)
            guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
                throw ChapterTitleAssetError.missingAsset(reference.fileName)
            }
            let asset = try ChapterTitleAssetManager.shared.importPackagedAsset(
                ChapterTitlePackagedAsset(id: reference.id, fileName: reference.fileName, mimeType: reference.mimeType, data: data)
            )
            idMap[reference.id] = asset.id
        }
        return idMap
    }

    private static func sanitizedFileName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.components(separatedBy: CharacterSet(charactersIn: "/\\?%*|\"<>:")).joined(separator: "-")
        return cleaned.isEmpty ? "高亮样式" : cleaned
    }
}
