import Foundation
import UIKit

/// 文件系统主题持久化管理器
///
/// 存储结构：
/// ```
/// ~/Documents/AppThemes/
///     {themeId}/
///         manifest.json              # 主题配置（不含二进制数据）
///         icons/
///             tab_{tab}_{state}.png   # Tab 图标
///         backgrounds/
///             bg_{scope}_{mode}.jpg   # 背景图
///         card-backgrounds/
///             card_light.png          # 卡片 9-slice 背景图
///             card_dark.png
///         covers/
///             cover_{index}.jpg       # 封面图
///             dark_cover_{index}.jpg
/// ```
///
/// 字体由 CustomFontService 全局唯一管理（~/Documents/CustomFonts/），
/// 主题仅通过 fontFamily 引用字体名，不在目录中存储字体副本。
/// 导出 .ctx 时会临时嵌入字体文件供接收方使用，导出完成后清理。
@MainActor
final class ThemeFileManager {
    static let shared = ThemeFileManager()
    
    private let fm = FileManager.default
    private let readerThemesSidecarDirectoryName = "reader_themes"

    private enum BundledReaderThemeSlot: String, Codable {
        case light
        case dark

        var bindingSlot: AppThemeReaderBindingSlot {
            switch self {
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    private struct BundledReaderThemeBinding: Codable {
        var slot: BundledReaderThemeSlot
        var presetFile: String
    }

    private struct BundledReaderThemesManifest: Codable {
        var formatVersion: Int = 1
        var bindings: [BundledReaderThemeBinding]
    }
    
    /// 主题存储根目录
    var themesBaseDir: URL {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("AppThemes", isDirectory: true)
    }
    
    /// 指定主题的目录
    func themeDir(for themeId: String) -> URL {
        themesBaseDir.appendingPathComponent(themeId, isDirectory: true)
    }
    
    private init() {
        try? fm.createDirectory(at: themesBaseDir, withIntermediateDirectories: true)
    }
    
    // MARK: - 保存主题
    
    func saveTheme(_ theme: AppTheme) throws {
        let dir = themeDir(for: theme.id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        
        var savedTheme = theme
        
        // 保存 Tab 图标
        savedTheme.tabIcons = try saveTabIconSet(theme.tabIcons, prefix: "tab", themeDir: dir)
        if let icons = theme.selectedTabIcons {
            savedTheme.selectedTabIcons = try saveTabIconSet(icons, prefix: "sel", themeDir: dir)
        }
        if let icons = theme.darkTabIcons {
            savedTheme.darkTabIcons = try saveTabIconSet(icons, prefix: "dark", themeDir: dir)
        }
        if let icons = theme.darkSelectedTabIcons {
            savedTheme.darkSelectedTabIcons = try saveTabIconSet(icons, prefix: "dark_sel", themeDir: dir)
        }
        
        // 保存阅读工具栏图标
        if let icons = theme.readerToolbarIcons {
            savedTheme.readerToolbarIcons = try saveReaderToolbarIconSet(icons, prefix: "rtb", themeDir: dir)
        }
        if let icons = theme.darkReaderToolbarIcons {
            savedTheme.darkReaderToolbarIcons = try saveReaderToolbarIconSet(icons, prefix: "dark_rtb", themeDir: dir)
        }
        
        // 保存背景图
        savedTheme.defaultBackground = try saveTabBackground(theme.defaultBackground, prefix: "default", themeDir: dir)
        var savedBgs: [String: TabBackground] = [:]
        for (key, bg) in theme.tabBackgrounds {
            savedBgs[key] = try saveTabBackground(bg, prefix: key, themeDir: dir)
        }
        savedTheme.tabBackgrounds = savedBgs
        
        // 保存封面图
        savedTheme.coverImageFiles = try saveCoverImages(
            theme.coverImageDatas,
            existingFileNames: theme.coverImageFiles,
            prefix: "cover",
            themeDir: dir
        )
        savedTheme.darkCoverImageFiles = try saveCoverImages(
            theme.darkCoverImageDatas,
            existingFileNames: theme.darkCoverImageFiles,
            prefix: "dark_cover",
            themeDir: dir
        )
        
        // 保存启动图（复用封面保存逻辑：仅按 prefix 命名、不裁剪，存于 covers/）
        savedTheme.splashImageFiles = try saveCoverImages(
            theme.splashImageDatas,
            existingFileNames: theme.splashImageFiles,
            prefix: "splash",
            themeDir: dir
        )
        savedTheme.darkSplashImageFiles = try saveCoverImages(
            theme.darkSplashImageDatas,
            existingFileNames: theme.darkSplashImageFiles,
            prefix: "dark_splash",
            themeDir: dir
        )

        savedTheme.cardBackground = try saveCardBackground(theme.cardBackground, themeDir: dir)

        // 保存字体文件
        savedTheme.fontFiles = try saveFontFiles(forTheme: theme, themeDir: dir)

        // 写 manifest.json（不含二进制数据）
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(savedTheme)
        try data.write(to: dir.appendingPathComponent("manifest.json"))
    }
    
    // MARK: - 加载主题
    
    func loadTheme(id: String) throws -> AppTheme {
        let dir = themeDir(for: id)
        return try loadTheme(from: dir)
    }
    
    func loadTheme(from dir: URL) throws -> AppTheme {
        let manifestURL = dir.appendingPathComponent("manifest.json")
        let data = try Data(contentsOf: manifestURL)
        var theme = try JSONDecoder().decode(AppTheme.self, from: data)
        
        // 水合（hydrate）二进制数据
        theme.tabIcons = hydrateTabIconSet(theme.tabIcons, themeDir: dir)
        if let icons = theme.selectedTabIcons {
            theme.selectedTabIcons = hydrateTabIconSet(icons, themeDir: dir)
        }
        if let icons = theme.darkTabIcons {
            theme.darkTabIcons = hydrateTabIconSet(icons, themeDir: dir)
        }
        if let icons = theme.darkSelectedTabIcons {
            theme.darkSelectedTabIcons = hydrateTabIconSet(icons, themeDir: dir)
        }
        
        // 水合阅读工具栏图标
        if let icons = theme.readerToolbarIcons {
            theme.readerToolbarIcons = hydrateReaderToolbarIconSet(icons, themeDir: dir)
        }
        if let icons = theme.darkReaderToolbarIcons {
            theme.darkReaderToolbarIcons = hydrateReaderToolbarIconSet(icons, themeDir: dir)
        }
        
        theme.defaultBackground = hydrateTabBackground(theme.defaultBackground, themeDir: dir)
        var hydratedBgs: [String: TabBackground] = [:]
        for (key, bg) in theme.tabBackgrounds {
            hydratedBgs[key] = hydrateTabBackground(bg, themeDir: dir)
        }
        theme.tabBackgrounds = hydratedBgs
        
        theme.coverImageDatas = hydrateCoverImages(theme.coverImageFiles, themeDir: dir)
        theme.darkCoverImageDatas = hydrateCoverImages(theme.darkCoverImageFiles, themeDir: dir)
        theme.splashImageDatas = hydrateCoverImages(theme.splashImageFiles, themeDir: dir)
        theme.darkSplashImageDatas = hydrateCoverImages(theme.darkSplashImageFiles, themeDir: dir)
        theme.cardBackground = hydrateCardBackground(theme.cardBackground, themeDir: dir)

        return theme
    }
    
    /// 加载所有自定义主题（排除指定 ID）
    func loadAllCustomThemes(excludeIds: Set<String> = []) -> [AppTheme] {
        guard let contents = try? fm.contentsOfDirectory(at: themesBaseDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        
        var themes: [AppTheme] = []
        for url in contents {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let themeId = url.lastPathComponent
            guard !excludeIds.contains(themeId) else { continue }
            
            if let theme = try? loadTheme(from: url), !theme.isBuiltIn {
                themes.append(theme)
            }
        }
        return themes
    }
    
    // MARK: - 删除
    
    func deleteTheme(id: String) {
        let dir = themeDir(for: id)
        try? fm.removeItem(at: dir)
    }
    
    func renameTheme(from oldId: String, to newId: String) throws {
        let oldDir = themeDir(for: oldId)
        let newDir = themeDir(for: newId)
        try fm.moveItem(at: oldDir, to: newDir)
    }
    
    /// 清理不再使用的主题目录
    func cleanupOrphanedThemes(activeIds: Set<String>) {
        guard let contents = try? fm.contentsOfDirectory(at: themesBaseDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for url in contents {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let themeId = url.lastPathComponent
            if !activeIds.contains(themeId) {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// 将已保存主题目录中的旧版内嵌字体迁移到 CustomFontService，并清理残留 fonts/ 目录。
    func normalizeStoredThemeResources() {
        guard let contents = try? fm.contentsOfDirectory(at: themesBaseDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for url in contents {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            normalizeThemeResources(id: url.lastPathComponent)
        }
    }

    @discardableResult
    func normalizeThemeResources(id: String) -> Bool {
        let dir = themeDir(for: id)
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else { return false }

        let fontsDir = dir.appendingPathComponent("fonts", isDirectory: true)
        let hadFontsDirectory = fm.fileExists(atPath: fontsDir.path)

        do {
            var theme = try loadTheme(from: dir)
            let hadFontFiles = !theme.fontFiles.isEmpty
            if hadFontFiles || hadFontsDirectory {
                importFontsToService(for: theme)
                theme.fontFiles = []
                try saveTheme(theme)
                return true
            }
        } catch {
            Logger.warning("整理主题资源失败: \(id), error: \(error.localizedDescription)", module: .general)
            if hadFontsDirectory {
                try? fm.removeItem(at: fontsDir)
            }
        }

        return false
    }
    
    // MARK: - ZIP 导出
    
    func exportThemeAsZip(_ theme: AppTheme) throws -> URL {
        // 先确保主题已保存到磁盘
        try saveTheme(theme)
        
        let dir = themeDir(for: theme.id)
        
        // 导出时临时嵌入字体文件（供接收方导入使用）
        let embeddedFont = try embedFontForExport(theme: theme, themeDir: dir)
        defer { cleanupEmbeddedFont(themeDir: dir, embedded: embeddedFont) }

        defer { cleanupBundledReaderThemes(themeDir: dir) }
        try embedBoundReaderThemesForExport(appThemeId: theme.id, themeDir: dir)
        
        let exportDir = fm.temporaryDirectory.appendingPathComponent("theme_export", isDirectory: true)
        try? fm.removeItem(at: exportDir)
        try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
        
        let safeName = theme.name.replacingOccurrences(of: "/", with: "_")
        let zipURL = exportDir.appendingPathComponent("\(safeName).zip")
        
        // 使用 NSFileCoordinator 创建 ZIP
        var coordinatorError: NSError?
        var innerError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: dir, options: .forUploading, error: &coordinatorError) { tempZipURL in
            do {
                if fm.fileExists(atPath: zipURL.path) {
                    try fm.removeItem(at: zipURL)
                }
                try fm.copyItem(at: tempZipURL, to: zipURL)
            } catch {
                innerError = error
            }
        }
        if let error = coordinatorError { throw error }
        if let error = innerError { throw error }

        return try CaySecureContainer.encryptFile(at: zipURL, kind: .theme)
    }
    
    // MARK: - ZIP 导入
    
    func importThemeFromZip(_ zipURL: URL) throws -> AppTheme {
        let accessing = zipURL.startAccessingSecurityScopedResource()
        defer { if accessing { zipURL.stopAccessingSecurityScopedResource() } }

        let decryptedZip = try CaySecureContainer.decryptFile(at: zipURL, kind: .theme, pathExtension: "zip")
        defer { try? fm.removeItem(at: decryptedZip) }

        let tempDir = fm.temporaryDirectory.appendingPathComponent("theme_import_\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: tempDir)

        try ZipUtility.extractZip(from: decryptedZip, to: tempDir)
        
        // 找到 manifest.json（可能在子目录中）
        let manifestURL: URL
        if fm.fileExists(atPath: tempDir.appendingPathComponent("manifest.json").path) {
            manifestURL = tempDir
        } else {
            // 检查是否 ZIP 中有一层目录包裹
            let contents = try fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: [.isDirectoryKey])
            if let subDir = contents.first(where: {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
                fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path)
            }) {
                manifestURL = subDir
            } else {
                // 尝试旧 JSON 格式（单个 JSON 文件）
                if let jsonFile = contents.first(where: { $0.pathExtension == "json" }) {
                    let data = try Data(contentsOf: jsonFile)
                    var theme = try JSONDecoder().decode(AppTheme.self, from: data)
                    theme.isBuiltIn = false
                    // 保存到文件系统
                    try saveTheme(theme)
                    try? fm.removeItem(at: tempDir)
                    return try loadTheme(id: theme.id)
                }
                try? fm.removeItem(at: tempDir)
                throw ThemeImportError.invalidArchive
            }
        }
        
        // 加载主题
        var theme = try loadTheme(from: manifestURL)
        theme.isBuiltIn = false
        
        // 移动到正式目录
        let destDir = themeDir(for: theme.id)
        if fm.fileExists(atPath: destDir.path) {
            try fm.removeItem(at: destDir)
        }
        try fm.copyItem(at: manifestURL, to: destDir)
        
        // 注册字体到统一字体管理（如果有）
        importFontsToService(for: theme)

        do {
            try importBundledReaderThemes(for: theme.id, themeDir: destDir)
            cleanupBundledReaderThemes(themeDir: destDir)
        } catch {
            try? fm.removeItem(at: destDir)
            try? fm.removeItem(at: tempDir)
            throw error
        }
        
        try? fm.removeItem(at: tempDir)
        return theme
    }

    // MARK: - .red 主题导入（Red App）

    /// 检测文件是否为 .red 格式（前 4 字节 = RED\x04）
    func isRedThemeFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4) else { return false }
        return header == Data([0x52, 0x45, 0x44, 0x04]) // "RED\x04"
    }

    /// 从 Red App 的 .red 文件导入外观主题
    func importThemeFromRedArchive(_ url: URL) throws -> AppTheme {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        // 1. 读取文件，去掉 4 字节 RED\x04 头
        var fileData = try Data(contentsOf: url)
        guard fileData.count > 4 else { throw ThemeImportError.invalidArchive }
        fileData.removeFirst(4)

        // 2. 写入临时 ZIP 并解压
        let tempZipURL = fm.temporaryDirectory
            .appendingPathComponent("red_import_\(UUID().uuidString).zip")
        try fileData.write(to: tempZipURL)
        defer { try? fm.removeItem(at: tempZipURL) }

        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("red_extract_\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: tempDir)
        try ZipUtility.extractZip(from: tempZipURL, to: tempDir)
        defer { try? fm.removeItem(at: tempDir) }

        // 3. 找到 theme.json（可能在子目录中）
        let themeJSONURL: URL
        let extractedRoot: URL
        if fm.fileExists(atPath: tempDir.appendingPathComponent("theme.json").path) {
            themeJSONURL = tempDir.appendingPathComponent("theme.json")
            extractedRoot = tempDir
        } else {
            let contents = try fm.contentsOfDirectory(at: tempDir,
                includingPropertiesForKeys: [.isDirectoryKey])
            if let subDir = contents.first(where: {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true &&
                fm.fileExists(atPath: $0.appendingPathComponent("theme.json").path)
            }) {
                themeJSONURL = subDir.appendingPathComponent("theme.json")
                extractedRoot = subDir
            } else {
                throw ThemeImportError.invalidArchive
            }
        }

        // 4. 解析 theme.json
        let jsonData = try Data(contentsOf: themeJSONURL)
        let redTheme = try JSONDecoder().decode(RedThemeJSON.self, from: jsonData)

        // 5. 转换为 AppTheme（imageData 已填充资源二进制数据）
        var theme = try RedThemeConverter.convert(redTheme: redTheme, extractedDir: extractedRoot)
        theme.isBuiltIn = false

        // 6. 写入磁盘（saveTheme 会自动把 imageData 写入文件并设置 imageFileName）
        try saveTheme(theme)

        // 7. 同时导入阅读主题（reader_schema）—— 浅色 + 深色双模式
        let lightReaderTheme: ReaderTheme?
        do {
            if let converted = try RedThemeConverter.convertReaderSchema(
                redTheme: redTheme,
                extractedDir: extractedRoot,
                isDark: false
            ) {
                lightReaderTheme = importReaderTheme(converted)
            } else {
                lightReaderTheme = nil
            }
        } catch {
            lightReaderTheme = nil
        }
        let darkReaderTheme: ReaderTheme?
        do {
            if let converted = try RedThemeConverter.convertReaderSchema(
                redTheme: redTheme,
                extractedDir: extractedRoot,
                isDark: true
            ) {
                darkReaderTheme = importReaderTheme(converted)
            } else {
                darkReaderTheme = nil
            }
        } catch {
            darkReaderTheme = nil
        }
        if lightReaderTheme != nil || darkReaderTheme != nil {
            AppThemeManager.shared.setReaderThemeBinding(
                for: theme.id,
                lightThemeId: lightReaderTheme?.id,
                darkThemeId: darkReaderTheme?.id,
                isEnabled: true,
                applyIfActive: false
            )
        }

        // 8. 从磁盘加载（水合 imageData 等运行时字段）
        return try loadTheme(id: theme.id)
    }

    /// 将转换后的阅读主题注册到 ThemeManager
    private func importReaderTheme(_ theme: ReaderTheme) -> ReaderTheme {
        ThemeManager.shared.addCustomTheme(theme)
    }

    // MARK: - 字体管理
    
    /// 将主题内嵌字体导入到 CustomFontService 统一管理，导入后清理主题目录中的字体副本
    func importFontsToService(for theme: AppTheme) {
        let dir = themeDir(for: theme.id)
        let fontService = CustomFontService.shared
        for fontFile in theme.fontFiles {
            let fontURL = dir.appendingPathComponent(fontFile)
            guard fm.fileExists(atPath: fontURL.path) else { continue }
            fontService.importFontFromLocalFile(fontURL)
        }
        // 字体已导入到 CustomFontService，清理主题目录中的副本
        let fontsDir = dir.appendingPathComponent("fonts", isDirectory: true)
        if fm.fileExists(atPath: fontsDir.path) {
            try? fm.removeItem(at: fontsDir)
        }
    }
    
    // MARK: - Private: 图标保存/加载
    
    private func saveTabIconSet(_ iconSet: TabIconSet, prefix: String, themeDir: URL) throws -> TabIconSet {
        var result = iconSet
        let iconsDir = themeDir.appendingPathComponent("icons", isDirectory: true)
        try fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        
        for tab in TabPage.allCases {
            var icon = iconSet[tab]
            if icon.type == .custom {
                let data = icon.imageData ?? dataForExistingResource(icon.imageFileName, themeDir: themeDir)
                if let data {
                    let fileName = "icons/\(prefix)_\(tab.rawValue).png"
                    try data.write(to: themeDir.appendingPathComponent(fileName))
                    icon.imageFileName = fileName
                    icon.imageData = nil // 不保留运行时数据到 JSON
                }
            }
            result[tab] = icon
        }
        return result
    }
    
    private func hydrateTabIconSet(_ iconSet: TabIconSet, themeDir: URL) -> TabIconSet {
        var result = iconSet
        for tab in TabPage.allCases {
            var icon = iconSet[tab]
            if icon.type == .custom, let fileName = icon.imageFileName {
                icon.imageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
            }
            result[tab] = icon
        }
        return result
    }
    
    // MARK: - Private: 阅读工具栏图标保存/加载
    
    private func saveReaderToolbarIconSet(_ iconSet: ReaderToolbarIconSet, prefix: String, themeDir: URL) throws -> ReaderToolbarIconSet {
        var result = iconSet
        let iconsDir = themeDir.appendingPathComponent("icons", isDirectory: true)
        try fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        
        for button in ReaderToolbarButton.allCases {
            var icon = iconSet[button]
            if icon.type == .custom {
                let data = icon.imageData ?? dataForExistingResource(icon.imageFileName, themeDir: themeDir)
                if let data {
                    let fileName = "icons/\(prefix)_\(button.rawValue).png"
                    try data.write(to: themeDir.appendingPathComponent(fileName))
                    icon.imageFileName = fileName
                    icon.imageData = nil
                }
            }
            result[button] = icon
        }
        return result
    }
    
    private func hydrateReaderToolbarIconSet(_ iconSet: ReaderToolbarIconSet, themeDir: URL) -> ReaderToolbarIconSet {
        var result = iconSet
        for button in ReaderToolbarButton.allCases {
            var icon = iconSet[button]
            if icon.type == .custom, let fileName = icon.imageFileName {
                icon.imageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
            }
            result[button] = icon
        }
        return result
    }
    
    // MARK: - Private: 背景图保存/加载
    
    private func saveTabBackground(_ bg: TabBackground, prefix: String, themeDir: URL) throws -> TabBackground {
        var result = bg
        let bgDir = themeDir.appendingPathComponent("backgrounds", isDirectory: true)
        try fm.createDirectory(at: bgDir, withIntermediateDirectories: true)
        
        if let data = bg.backgroundImageData {
            let fileName = "backgrounds/bg_\(prefix)_light.jpg"
            try data.write(to: themeDir.appendingPathComponent(fileName))
            result.backgroundImageFile = fileName
            result.backgroundImageData = nil
        }
        if let data = bg.darkBackgroundImageData {
            let fileName = "backgrounds/bg_\(prefix)_dark.jpg"
            try data.write(to: themeDir.appendingPathComponent(fileName))
            result.darkBackgroundImageFile = fileName
            result.darkBackgroundImageData = nil
        }
        return result
    }
    
    private func hydrateTabBackground(_ bg: TabBackground, themeDir: URL) -> TabBackground {
        var result = bg
        if let fileName = bg.backgroundImageFile {
            result.backgroundImageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
        }
        if let fileName = bg.darkBackgroundImageFile {
            result.darkBackgroundImageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
        }
        return result
    }

    // MARK: - Private: 卡片背景图保存/加载

    private func saveCardBackground(_ cardBackground: AppThemeCardBackground, themeDir: URL) throws -> AppThemeCardBackground {
        var result = cardBackground
        let imageDir = themeDir.appendingPathComponent("card-backgrounds", isDirectory: true)
        try fm.createDirectory(at: imageDir, withIntermediateDirectories: true)

        result.backgroundImageFile = try saveSingleThemeImage(
            cardBackground.backgroundImageData,
            existingFileName: cardBackground.backgroundImageFile,
            prefix: "card_light",
            directoryName: "card-backgrounds",
            themeDir: themeDir
        )
        result.backgroundImageData = nil

        result.darkBackgroundImageFile = try saveSingleThemeImage(
            cardBackground.darkBackgroundImageData,
            existingFileName: cardBackground.darkBackgroundImageFile,
            prefix: "card_dark",
            directoryName: "card-backgrounds",
            themeDir: themeDir
        )
        result.darkBackgroundImageData = nil

        return result
    }

    private func hydrateCardBackground(_ cardBackground: AppThemeCardBackground, themeDir: URL) -> AppThemeCardBackground {
        var result = cardBackground
        if let fileName = cardBackground.backgroundImageFile {
            result.backgroundImageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
        }
        if let fileName = cardBackground.darkBackgroundImageFile {
            result.darkBackgroundImageData = try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
        }
        return result
    }

    private func saveSingleThemeImage(
        _ data: Data?,
        existingFileName: String?,
        prefix: String,
        directoryName: String,
        themeDir: URL
    ) throws -> String? {
        if let data {
            let imageDir = themeDir.appendingPathComponent(directoryName, isDirectory: true)
            try fm.createDirectory(at: imageDir, withIntermediateDirectories: true)
            let ext = imageFileExtension(for: data, existingFileName: existingFileName)
            let fileName = "\(directoryName)/\(prefix).\(ext)"
            try data.write(to: themeDir.appendingPathComponent(fileName), options: .atomic)
            return fileName
        }

        guard let existingFileName else { return nil }
        let existingURL = themeDir.appendingPathComponent(existingFileName)
        return fm.fileExists(atPath: existingURL.path) ? existingFileName : nil
    }

    private func imageFileExtension(for data: Data, existingFileName: String?) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if data.starts(with: [0x52, 0x49, 0x46, 0x46]) { return "webp" }
        if let existing = existingFileName.map({ URL(fileURLWithPath: $0).pathExtension.lowercased() }),
           !existing.isEmpty {
            return existing
        }
        return "png"
    }
    
    // MARK: - Private: 封面图保存/加载
    
    private func saveCoverImages(_ datas: [Data], existingFileNames: [String], prefix: String, themeDir: URL) throws -> [String] {
        guard !datas.isEmpty else {
            return existingFileNames.filter { fm.fileExists(atPath: themeDir.appendingPathComponent($0).path) }
        }

        let coversDir = themeDir.appendingPathComponent("covers", isDirectory: true)
        try fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        
        var fileNames: [String] = []
        for (index, data) in datas.enumerated() {
            // PNG 文件头: 89 50 4E 47
            let isPNG = data.count >= 4 && data.starts(with: [0x89, 0x50, 0x4E, 0x47])
            let ext = isPNG ? "png" : "jpg"
            let fileName = "covers/\(prefix)_\(index).\(ext)"
            try data.write(to: themeDir.appendingPathComponent(fileName))
            fileNames.append(fileName)
        }
        return fileNames
    }
    
    private func hydrateCoverImages(_ fileNames: [String], themeDir: URL) -> [Data] {
        fileNames.compactMap { try? Data(contentsOf: themeDir.appendingPathComponent($0)) }
    }

    private func dataForExistingResource(_ fileName: String?, themeDir: URL) -> Data? {
        guard let fileName else { return nil }
        return try? Data(contentsOf: themeDir.appendingPathComponent(fileName))
    }
    
    // MARK: - Private: 字体文件（全局由 CustomFontService 管理）
    
    /// 常规保存时不复制字体文件到主题目录，仅清理可能存在的残留
    private func saveFontFiles(forTheme theme: AppTheme, themeDir: URL) throws -> [String] {
        let fontsDir = themeDir.appendingPathComponent("fonts", isDirectory: true)
        if fm.fileExists(atPath: fontsDir.path) {
            try? fm.removeItem(at: fontsDir)
        }
        return []
    }
    
    /// 导出时临时将字体嵌入主题目录并更新 manifest，返回嵌入信息
    private func embedFontForExport(theme: AppTheme, themeDir: URL) throws -> (fontFile: String, manifestBackup: Data)? {
        guard let fontFamily = theme.fontFamily, fontFamily != "System" else { return nil }
        let fontService = CustomFontService.shared
        guard let fontInfo = fontService.importedFonts.first(where: { $0.postScriptName == fontFamily }) else { return nil }
        
        let srcURL = fontService.fontsDirectory.appendingPathComponent(fontInfo.fileName)
        guard fm.fileExists(atPath: srcURL.path) else { return nil }
        
        // 复制字体文件
        let fontsDir = themeDir.appendingPathComponent("fonts", isDirectory: true)
        try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        let destFileName = "fonts/\(exportFontFileName(for: fontInfo))"
        let destURL = themeDir.appendingPathComponent(destFileName)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: srcURL, to: destURL)
        
        // 备份原始 manifest 并写入包含 fontFiles 的版本
        let manifestURL = themeDir.appendingPathComponent("manifest.json")
        let originalData = try Data(contentsOf: manifestURL)
        var exportTheme = try JSONDecoder().decode(AppTheme.self, from: originalData)
        exportTheme.fontFiles = [destFileName]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(exportTheme).write(to: manifestURL)
        
        return (fontFile: destFileName, manifestBackup: originalData)
    }

    private func exportFontFileName(for fontInfo: CustomFontService.FontInfo) -> String {
        let rawName = fontInfo.originalFileName ?? fontInfo.fileName
        let fileName = URL(fileURLWithPath: rawName).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return fileName.isEmpty ? fontInfo.fileName : fileName
    }
    
    /// 导出完成后清理临时嵌入的字体文件并恢复 manifest
    private func cleanupEmbeddedFont(themeDir: URL, embedded: (fontFile: String, manifestBackup: Data)?) {
        guard let embedded else { return }
        // 删除临时字体目录
        let fontsDir = themeDir.appendingPathComponent("fonts", isDirectory: true)
        try? fm.removeItem(at: fontsDir)
        // 恢复原始 manifest（不含 fontFiles）
        let manifestURL = themeDir.appendingPathComponent("manifest.json")
        try? embedded.manifestBackup.write(to: manifestURL)
    }

    private func embedBoundReaderThemesForExport(appThemeId: String, themeDir: URL) throws {
        let sidecarDir = themeDir.appendingPathComponent(readerThemesSidecarDirectoryName, isDirectory: true)
        try? fm.removeItem(at: sidecarDir)

        guard let appThemeBinding = AppThemeManager.shared.readerThemeBinding(for: appThemeId),
              appThemeBinding.isEnabled else { return }

        let requestedSlots: [(BundledReaderThemeSlot, String?)] = [
            (.light, appThemeBinding.lightThemeId),
            (.dark, appThemeBinding.darkThemeId)
        ]

        var presetFilesByReaderThemeId: [String: String] = [:]
        var bindings: [BundledReaderThemeBinding] = []

        for (slot, readerThemeId) in requestedSlots {
            guard let readerThemeId else {
                continue
            }
            guard let readerTheme = ThemeManager.shared.themes.first(where: { $0.id == readerThemeId }) else {
                throw ThemeFileError.missingBoundReaderTheme(readerThemeId)
            }

            let presetFile: String
            if let existing = presetFilesByReaderThemeId[readerTheme.id] {
                presetFile = existing
            } else {
                if !fm.fileExists(atPath: sidecarDir.path) {
                    try fm.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
                }
                presetFile = "reader_\(presetFilesByReaderThemeId.count).qipreset"
                let exportedPresetURL = try ReaderPresetFileManager.shared.exportPresetAsZip(readerTheme)
                let destination = sidecarDir.appendingPathComponent(presetFile)
                try? fm.removeItem(at: destination)
                try fm.copyItem(at: exportedPresetURL, to: destination)
                presetFilesByReaderThemeId[readerTheme.id] = presetFile
            }

            bindings.append(BundledReaderThemeBinding(slot: slot, presetFile: presetFile))
        }

        guard !bindings.isEmpty else {
            try? fm.removeItem(at: sidecarDir)
            return
        }

        let manifest = BundledReaderThemesManifest(bindings: bindings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: sidecarDir.appendingPathComponent("manifest.json"))
    }

    private func importBundledReaderThemes(for appThemeId: String, themeDir: URL) throws {
        let sidecarDir = themeDir.appendingPathComponent(readerThemesSidecarDirectoryName, isDirectory: true)
        let manifestURL = sidecarDir.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else { return }

        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(BundledReaderThemesManifest.self, from: data)
        var importedReaderThemesByPresetFile: [String: ReaderTheme] = [:]
        var lightThemeId: String?
        var darkThemeId: String?

        for binding in manifest.bindings {
            let readerTheme: ReaderTheme
            if let imported = importedReaderThemesByPresetFile[binding.presetFile] {
                readerTheme = imported
            } else {
                let presetURL = sidecarDir.appendingPathComponent(binding.presetFile)
                guard fm.fileExists(atPath: presetURL.path) else {
                    throw ThemeImportError.invalidArchive
                }
                let importedPreset = try ReaderPresetFileManager.shared.importPresetFromZip(presetURL)
                readerTheme = ThemeManager.shared.addCustomTheme(importedPreset)
                importedReaderThemesByPresetFile[binding.presetFile] = readerTheme
            }

            switch binding.slot.bindingSlot {
            case .light:
                lightThemeId = readerTheme.id
            case .dark:
                darkThemeId = readerTheme.id
            }
        }

        if lightThemeId != nil || darkThemeId != nil {
            AppThemeManager.shared.setReaderThemeBinding(
                for: appThemeId,
                lightThemeId: lightThemeId,
                darkThemeId: darkThemeId,
                isEnabled: true,
                applyIfActive: false
            )
        }
    }

    private func cleanupBundledReaderThemes(themeDir: URL) {
        let sidecarDir = themeDir.appendingPathComponent(readerThemesSidecarDirectoryName, isDirectory: true)
        try? fm.removeItem(at: sidecarDir)
    }
    
    // MARK: - 错误类型
    
    enum ThemeImportError: LocalizedError {
        case invalidArchive
        
        var errorDescription: String? {
            switch self {
            case .invalidArchive: return "无效的主题文件"
            }
        }
    }

    enum ThemeFileError: LocalizedError {
        case missingBoundReaderTheme(String)

        var errorDescription: String? {
            switch self {
            case .missingBoundReaderTheme(let id):
                return "绑定的阅读主题不存在：\(id)"
            }
        }
    }
}
