import Foundation
import UniformTypeIdentifiers

struct ChapterTitleDesignerProject: Codable, Equatable {
    var schemaVersion: Int
    var canvas: Canvas
    var elements: [Element]
    var css: String
    var assets: [ProjectAsset]

    struct Canvas: Codable, Equatable {
        var height: Double
        var backgroundColor: String?
        var backgroundAssetId: String?

        init(height: Double = 144, backgroundColor: String? = nil, backgroundAssetId: String? = nil) {
            self.height = height
            self.backgroundColor = backgroundColor
            self.backgroundAssetId = backgroundAssetId
        }
    }

    struct Element: Codable, Identifiable, Equatable {
        var id: String
        var type: ElementType
        var selector: String
        var locked: Bool
        var visible: Bool
        var content: String?
        var assetId: String?
        var css: [String: String]

        init(
            id: String,
            type: ElementType,
            selector: String,
            locked: Bool = false,
            visible: Bool = true,
            content: String? = nil,
            assetId: String? = nil,
            css: [String: String] = [:]
        ) {
            self.id = id
            self.type = type
            self.selector = selector
            self.locked = locked
            self.visible = visible
            self.content = content
            self.assetId = assetId
            self.css = css
        }
    }

    enum ElementType: String, Codable, Equatable {
        case chapterNumber
        case chapterName
        case decoration
        case backgroundImage
        case image
        case text
        case box
        case line
    }

    struct ProjectAsset: Codable, Identifiable, Equatable {
        var id: String
        var url: String?
        var name: String?
        var mimeType: String?

        init(id: String, url: String? = nil, name: String? = nil, mimeType: String? = nil) {
            self.id = id
            self.url = url
            self.name = name
            self.mimeType = mimeType
        }
    }

    init(
        schemaVersion: Int = 1,
        canvas: Canvas = Canvas(),
        elements: [Element],
        css: String,
        assets: [ProjectAsset] = []
    ) {
        self.schemaVersion = schemaVersion
        self.canvas = canvas
        self.elements = elements
        self.css = css
        self.assets = assets
    }

    // 此前的 defaultProject(htmlTemplate:) 已删除：设计器现在完全跟随外部的章节标题模板，
    // 不再维护设计器专属的"预置元素"集合。

    static func decode(from json: String?) -> ChapterTitleDesignerProject? {
        guard let json, let data = json.data(using: .utf8), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(ChapterTitleDesignerProject.self, from: data)
    }

    func encodedJSON() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct ChapterTitleDesignerSavePayload: Codable, Equatable {
    var htmlTemplate: String
    var projectJSON: String
    var assetIds: [String]
    var canvasHeight: Double

    enum CodingKeys: String, CodingKey {
        case htmlTemplate
        case projectJSON
        case projectJson
        case project
        case assetIds
        case canvasHeight
    }

    init(htmlTemplate: String, projectJSON: String, assetIds: [String], canvasHeight: Double) {
        self.htmlTemplate = htmlTemplate
        self.projectJSON = projectJSON
        self.assetIds = assetIds
        self.canvasHeight = canvasHeight
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        htmlTemplate = try container.decode(String.self, forKey: .htmlTemplate)
        if let value = try container.decodeIfPresent(String.self, forKey: .projectJSON) {
            projectJSON = value
        } else if let value = try container.decodeIfPresent(String.self, forKey: .projectJson) {
            projectJSON = value
        } else if let project = try container.decodeIfPresent(ChapterTitleDesignerProject.self, forKey: .project),
                  let json = project.encodedJSON() {
            projectJSON = json
        } else {
            projectJSON = ""
        }
        assetIds = try container.decodeIfPresent([String].self, forKey: .assetIds) ?? []
        canvasHeight = try container.decodeIfPresent(Double.self, forKey: .canvasHeight) ?? 144
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(htmlTemplate, forKey: .htmlTemplate)
        try container.encode(projectJSON, forKey: .projectJSON)
        try container.encode(assetIds, forKey: .assetIds)
        try container.encode(canvasHeight, forKey: .canvasHeight)
    }

    func normalized() -> ChapterTitleDesignerSavePayload {
        let ids = ChapterTitleAssetManager.extractAssetIDs(from: [htmlTemplate, projectJSON] + assetIds)
        return ChapterTitleDesignerSavePayload(
            htmlTemplate: htmlTemplate,
            projectJSON: projectJSON,
            assetIds: ids,
            canvasHeight: min(max(canvasHeight, 80), 360)
        )
    }
}

struct ChapterTitleStylePackage: Codable, Equatable {
    var version: Int
    var exportedAt: Date
    var name: String?
    var light: ChapterTitleConfig
    var dark: ChapterTitleConfig
    var customPresets: [ReadingSettings.ChapterTitlePreset]?
    var assets: [ChapterTitlePackagedAsset]

    init(
        version: Int = 4,
        exportedAt: Date = Date(),
        name: String? = nil,
        light: ChapterTitleConfig,
        dark: ChapterTitleConfig,
        customPresets: [ReadingSettings.ChapterTitlePreset]? = nil,
        assets: [ChapterTitlePackagedAsset] = []
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.name = name
        self.light = light
        self.dark = dark
        self.customPresets = customPresets
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case version
        case exportedAt
        case name
        case light
        case dark
        case config
        case customPresets
        case assets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        name = try container.decodeIfPresent(String.self, forKey: .name)
        if let lightConfig = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .light) {
            light = lightConfig
            dark = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .dark) ?? lightConfig
        } else if let singleConfig = try container.decodeIfPresent(ChapterTitleConfig.self, forKey: .config) {
            light = singleConfig
            dark = singleConfig
        } else {
            throw ChapterTitleStyleFileError.invalidFile
        }
        customPresets = try container.decodeIfPresent([ReadingSettings.ChapterTitlePreset].self, forKey: .customPresets)
        assets = try container.decodeIfPresent([ChapterTitlePackagedAsset].self, forKey: .assets) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(exportedAt, forKey: .exportedAt)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(light, forKey: .light)
        try container.encode(dark, forKey: .dark)
        try container.encodeIfPresent(customPresets, forKey: .customPresets)
        try container.encode(assets, forKey: .assets)
    }
}

struct ChapterTitleStyleLibrary: Equatable {
    var light: ChapterTitleConfig
    var dark: ChapterTitleConfig
    var customPresets: [ReadingSettings.ChapterTitlePreset]
}

struct ChapterTitleStyleImportSummary: Equatable {
    let importedCount: Int
    let importedNames: [String]

    var primaryName: String? {
        importedNames.first
    }
}

enum ChapterTitleStyleFileError: LocalizedError {
    case invalidFile
    case missingAssets([String])

    var errorDescription: String? {
        switch self {
        case .invalidFile:
            return "无效的章节标题样式文件。"
        case .missingAssets(let ids):
            return "样式引用的图片资源不存在，已停止导出：\(ids.joined(separator: ", "))"
        }
    }
}

extension UTType {
    static let qiChapterTitleStyle = UTType(exportedAs: "com.cay.chapter-title-style", conformingTo: .json)
}

enum ChapterTitleStyleFileService {
    static func makePackage(
        styleName: String,
        light: ChapterTitleConfig,
        dark: ChapterTitleConfig,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> ChapterTitleStylePackage {
        let refreshedLight = refreshedConfig(light)
        let refreshedDark = refreshedConfig(dark)
        let assetIds = ChapterTitleAssetManager.extractAssetIDs(from: [
            refreshedLight.htmlTemplate,
            refreshedLight.designerProjectJSON,
            refreshedDark.htmlTemplate,
            refreshedDark.designerProjectJSON
        ])
        let missing = assetManager.validateAssetReferences(assetIds)
        guard missing.isEmpty else {
            throw ChapterTitleStyleFileError.missingAssets(missing)
        }
        let assets = try assetIds.map { try assetManager.packagedAsset(for: $0) }

        return ChapterTitleStylePackage(
            name: normalizedName(styleName, fallback: "章节标题样式"),
            light: refreshedLight,
            dark: refreshedDark,
            customPresets: nil,
            assets: assets
        )
    }

    static func exportFile(
        styleName: String,
        light: ChapterTitleConfig,
        dark: ChapterTitleConfig,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> URL {
        let package = try makePackage(styleName: styleName, light: light, dark: dark, assetManager: assetManager)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(package)

        let fileName = "\(safeFileName(package.name ?? "章节标题样式")).styles"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        try? FileManager.default.removeItem(at: tempURL)
        try data.write(to: tempURL, options: .atomic)
        return tempURL
    }

    @discardableResult
    static func importPackageData(
        _ data: Data,
        sourceName: String,
        into library: inout ChapterTitleStyleLibrary,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> ChapterTitleStyleImportSummary {
        let package = try decodePackage(from: data)
        let idMap = try importAssets(package.assets, assetManager: assetManager)

        var importedPresets: [ReadingSettings.ChapterTitlePreset] = []
        var usedNames = Set(library.customPresets.map(\.name))
        let rootName = uniqueName(
            package.name ?? normalizedName(sourceName, fallback: "导入样式"),
            existing: usedNames
        )
        usedNames.insert(rootName)
        let light = rewriteConfig(package.light, idMap: idMap)
        let dark = rewriteConfig(package.dark, idMap: idMap)
        importedPresets.append(
            makePreset(
                name: rootName,
                light: light,
                dark: dark
            )
        )

        for preset in package.customPresets ?? [] {
            let name = uniqueName(preset.name, existing: usedNames)
            usedNames.insert(name)
            importedPresets.append(rewritePreset(preset, name: name, idMap: idMap))
        }

        library.customPresets.insert(contentsOf: importedPresets, at: 0)
        return ChapterTitleStyleImportSummary(
            importedCount: importedPresets.count,
            importedNames: importedPresets.map(\.name)
        )
    }

    static func importPrimaryConfigs(
        from package: ChapterTitleStylePackage,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> (light: ChapterTitleConfig, dark: ChapterTitleConfig) {
        let idMap = try importAssets(package.assets, assetManager: assetManager)
        return (
            light: rewriteConfig(package.light, idMap: idMap),
            dark: rewriteConfig(package.dark, idMap: idMap)
        )
    }

    static func importPrimaryConfig(
        from package: ChapterTitleStylePackage,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> ChapterTitleConfig {
        try importPrimaryConfigs(from: package, assetManager: assetManager).light
    }

    @MainActor
    @discardableResult
    static func importFile(
        from url: URL,
        into settings: ReadingSettings = .shared,
        assetManager: ChapterTitleAssetManager = .shared
    ) throws -> ChapterTitleStyleImportSummary {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        var library = ChapterTitleStyleLibrary(
            light: settings.chapterTitleConfig,
            dark: settings.darkChapterTitleConfig,
            customPresets: settings.chapterTitleCustomPresets
        )
        let summary = try importPackageData(
            data,
            sourceName: url.deletingPathExtension().lastPathComponent,
            into: &library,
            assetManager: assetManager
        )
        settings.chapterTitleCustomPresets = library.customPresets
        return summary
    }

    private static func decodePackage(from data: Data) throws -> ChapterTitleStylePackage {
        let decoder = JSONDecoder()
        if let package = try? decoder.decode(ChapterTitleStylePackage.self, from: data) {
            return package
        }
        throw ChapterTitleStyleFileError.invalidFile
    }

    private static func importAssets(
        _ assets: [ChapterTitlePackagedAsset],
        assetManager: ChapterTitleAssetManager
    ) throws -> [String: String] {
        var idMap: [String: String] = [:]
        for asset in assets {
            let imported = try assetManager.importPackagedAsset(asset)
            idMap[asset.id] = imported.id
        }
        return idMap
    }

    private static func makePreset(
        name: String,
        light: ChapterTitleConfig,
        dark: ChapterTitleConfig
    ) -> ReadingSettings.ChapterTitlePreset {
        ReadingSettings.ChapterTitlePreset(
            name: name,
            template: light.htmlTemplate,
            darkTemplate: dark.htmlTemplate,
            useCustomFont: light.useCustomFont,
            lightConfig: light,
            darkConfig: dark
        )
    }

    private static func rewritePreset(
        _ preset: ReadingSettings.ChapterTitlePreset,
        name: String,
        idMap: [String: String]
    ) -> ReadingSettings.ChapterTitlePreset {
        let lightConfig = preset.lightConfig.map { rewriteConfig($0, idMap: idMap) }
        let darkConfig = preset.darkConfig.map { rewriteConfig($0, idMap: idMap) }
        let template = lightConfig?.htmlTemplate
            ?? ChapterTitleAssetManager.rewriteAssetIDs(in: preset.template, idMap: idMap)
        let darkTemplate = darkConfig?.htmlTemplate
            ?? preset.darkTemplate.map { ChapterTitleAssetManager.rewriteAssetIDs(in: $0, idMap: idMap) }

        return ReadingSettings.ChapterTitlePreset(
            name: name,
            template: template,
            darkTemplate: darkTemplate,
            height: preset.height,
            useCustomFont: lightConfig?.useCustomFont ?? preset.useCustomFont,
            lightConfig: lightConfig,
            darkConfig: darkConfig
        )
    }

    private static func rewriteConfig(_ config: ChapterTitleConfig, idMap: [String: String]) -> ChapterTitleConfig {
        var rewritten = config
        rewritten.htmlTemplate = ChapterTitleAssetManager.rewriteAssetIDs(in: rewritten.htmlTemplate, idMap: idMap)
        rewritten.designerProjectJSON = ChapterTitleAssetManager.rewriteAssetIDs(in: rewritten.designerProjectJSON, idMap: idMap)
        return refreshedConfig(rewritten)
    }

    private static func refreshedConfig(_ config: ChapterTitleConfig) -> ChapterTitleConfig {
        var refreshed = config
        refreshed.assetIds = ChapterTitleAssetManager.extractAssetIDs(from: [
            refreshed.htmlTemplate,
            refreshed.designerProjectJSON
        ])
        return refreshed
    }

    private static func normalizedName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func uniqueName(_ name: String, existing: Set<String>) -> String {
        let base = normalizedName(name, fallback: "导入样式")
        guard existing.contains(base) else { return base }
        var index = 2
        while existing.contains("\(base) \(index)") {
            index += 1
        }
        return "\(base) \(index)"
    }

    private static func safeFileName(_ name: String) -> String {
        let cleaned = normalizedName(name, fallback: "章节标题样式")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty ? "章节标题样式" : cleaned
    }
}
