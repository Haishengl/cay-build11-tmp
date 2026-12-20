import Foundation
import SwiftUI
import UIKit

// MARK: - .red theme.json Codable Models

/// Red 阅读 App 的 .red 外观主题顶层结构
struct RedThemeJSON: Codable {
    let name: String
    let light: RedThemeModeColors
    let dark: RedThemeModeColors?
}

/// .red 主题中单套配色（light / dark）
struct RedThemeModeColors: Codable {
    let primaryColor: String?          // #AARRGGBB — 部分主题可能缺失
    let backgroundColor: String?       // #AARRGGBB
    let foregroundColor: String?       // #AARRGGBB
    let mutedForegroundColor: String?  // #AARRGGBB
    let cardColor: String?             // #AARRGGBB
    let cardForegroundColor: String?   // #AARRGGBB
    let popoverColor: String?          // #AARRGGBB
    let mutedColor: String?            // #AARRGGBB
    let borderColor: String?           // #AARRGGBB
    let accentColor: String?           // #AARRGGBB
    let backgroundImage: String?       // hash — 指向 light/theme_bg.img
    let coverGalleryId: String?        // UUID — 指向 cover_gallery/{uuid}/
    let navbarPackId: String?          // UUID — 指向 navbar_pack/{uuid}/
    let readerColorSchemaId: String?   // UUID — 指向 reader_schema/{uuid}/
    let customSplashId: String?        // UUID — 指向 custom_splash/{uuid}/
    let searchFieldBorder: Bool?
    let searchFieldBackgroundColor: String?
    let switchBorder: Bool?
    let shelfColor: String?
    let cardRadius: Double?
    let enabled: Bool?                 // dark block 中标记深色模式是否启用
}

/// .red 启动图 custom_splash/{uuid}/meta.json 结构（仅取需要的字段）
struct RedSplashMeta: Codable {
    let fixedDurationMs: Int?
    let enabled: Bool?
}

// MARK: - Conversion Engine

enum RedThemeConverter {

    enum ConversionError: LocalizedError {
        case missingThemeJSON
        case invalidColor(String)
        case assetNotFound(String)

        var errorDescription: String? {
            switch self {
            case .missingThemeJSON:
                return "主题文件中缺少 theme.json"
            case .invalidColor(let hex):
                return "无效的颜色值: \(hex)"
            case .assetNotFound(let path):
                return "找不到资源文件: \(path)"
            }
        }
    }

    // MARK: - Tab Mapping

    /// Red App tab 名称 → cayReader 支持的 TabPage
    private static let redTabMap: [String: TabPage] = [
        "bookshelf":  .bookshelf,
        "home":       .explore,
        "feature":    .search,
        "statistics": .stats,
        "settings":   .settings,
    ]

    // MARK: - Color Helpers

    /// 将 #AARRGGBB（8 位）或 #RRGGBB（6 位）转为 6 位 RRGGBB 大写。
    /// cayReader 的 normalizedRGBHex 不接受 8 位格式，需去 AA 前缀。
    static func aarrggbbToRRGGBB(_ hex: String) -> String? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutHash = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard withoutHash.allSatisfy({ $0.isHexDigit }) else { return nil }
        switch withoutHash.count {
        case 6:
            return withoutHash.uppercased()
        case 8:
            return String(withoutHash.suffix(6)).uppercased()
        default:
            return nil
        }
    }

    /// 安全转换颜色，失败返回默认黑色
    private static func colorOrBlack(_ hex: String?) -> String {
        guard let h = hex, let result = aarrggbbToRRGGBB(h) else { return "000000" }
        return result
    }

    /// 安全转换颜色，失败返回默认白色
    private static func colorOrWhite(_ hex: String?) -> String {
        guard let h = hex, let result = aarrggbbToRRGGBB(h) else { return "FFFFFF" }
        return result
    }

    // MARK: - Default TabIconSet

    private static func defaultTabIconSet() -> TabIconSet {
        TabIconSet(
            bookshelf: .sfSymbol(TabPage.bookshelf.defaultSFSymbol),
            explore: .sfSymbol(TabPage.explore.defaultSFSymbol),
            search: .sfSymbol(TabPage.search.defaultSFSymbol),
            stats: .sfSymbol(TabPage.stats.defaultSFSymbol),
            settings: .sfSymbol(TabPage.settings.defaultSFSymbol)
        )
    }

    // MARK: - Asset Helpers

    /// 解析 Red App 资源目录：先尝试直接路径，失败则搜索 UUID 子目录
    private static func resolveRedAssetDir(_ extractedDir: URL, _ category: String, _ assetId: String) -> URL? {
        let direct = extractedDir.appendingPathComponent("\(category)/\(assetId)")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        return findUUIDSubdirectory(in: extractedDir.appendingPathComponent(category))
    }

    /// 从 Red App navbar_pack 目录加载图标到 TabIconSet
    private static func loadTabIcons(
        from iconDir: URL,
        into tabIcons: inout TabIconSet,
        selectedInto selTabIcons: inout TabIconSet
    ) {
        for (redTab, qiTab) in redTabMap {
            let normalFile = iconDir.appendingPathComponent("\(redTab)_normal.png")
            let selectedFile = iconDir.appendingPathComponent("\(redTab)_selected.png")

            if let rawData = try? Data(contentsOf: normalFile), !rawData.isEmpty,
               let uiImage = UIImage(data: rawData),
               let processed = AppThemeManager.processTabIcon(uiImage) {
                tabIcons[qiTab] = .custom(imageData: processed)
            }
            if let rawData = try? Data(contentsOf: selectedFile), !rawData.isEmpty,
               let uiImage = UIImage(data: rawData),
               let processed = AppThemeManager.processTabIcon(uiImage) {
                selTabIcons[qiTab] = .custom(imageData: processed)
            }
        }
    }

    /// 在目录 `dir` 中查找单一子目录（UUID 命名），返回第一个子目录 URL
    private static func findUUIDSubdirectory(in dir: URL, fm: FileManager = .default) -> URL? {
        guard let contents = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return nil }
        return contents.first {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    /// 通过文件头魔数检测图片格式扩展名
    private static func imageExtension(for data: Data) -> String {
        if data.count >= 4 {
            // PNG: 89 50 4E 47
            if data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47 {
                return "png"
            }
            // JPEG: FF D8 FF
            if data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF {
                return "jpg"
            }
        }
        return "jpg" // fallback
    }

    // MARK: - Core Conversion

    /// 将 .red 主题转换为 cayReader AppTheme。
    ///
    /// - Parameters:
    ///   - redTheme: 解析好的 .red theme.json
    ///   - extractedDir: .red ZIP 解压根目录（theme.json 所在目录）
    /// - Returns: 转换后的 AppTheme（imageData 已填充资源数据，imageFileName 为 nil，
    ///            由 ThemeFileManager.saveTheme 统一落盘并设置 imageFileName）
    static func convert(
        redTheme: RedThemeJSON,
        extractedDir: URL
    ) throws -> AppTheme {

        let themeId = UUID().uuidString
        let light = redTheme.light
        let dark = redTheme.dark
        // .red 的 dark.enabled 只控制 Red App 是否跟随系统深色模式切换外观。
        // cayReader 始终需要在深色模式下应用一组深色颜色，因此只要 dark block 存在就使用，
        // 忽略 enabled 标记（所有示例主题的 dark block 都包含了正确的深色配色）。
        let hasDarkBlock = dark != nil

        // ---- 颜色映射 ----
        let accentColorHex = colorOrBlack(light.accentColor)
        let darkAccentColorHex: String? = hasDarkBlock ? aarrggbbToRRGGBB(dark?.accentColor ?? "") : nil

        let primaryTextColorHex = colorOrBlack(light.foregroundColor)
        let secondaryTextColorHex = colorOrBlack(light.mutedForegroundColor)
        let tertiaryTextColorHex = colorOrBlack(light.mutedColor ?? light.mutedForegroundColor)

        let darkPrimaryTextColorHex = hasDarkBlock ? colorOrBlack(dark?.foregroundColor) : primaryTextColorHex
        let darkSecondaryTextColorHex = hasDarkBlock ? colorOrBlack(dark?.mutedForegroundColor) : secondaryTextColorHex
        let darkTertiaryTextColorHex = hasDarkBlock ? colorOrBlack(dark?.mutedColor ?? dark?.mutedForegroundColor) : tertiaryTextColorHex

        // ---- 背景 ----
        var defaultBg = TabBackground(
            lightPrimary: Color(hex: colorOrWhite(light.backgroundColor)),
            lightSecondary: Color(hex: colorOrBlack(light.cardColor)),
            darkPrimary: Color(hex: hasDarkBlock ? colorOrBlack(dark?.backgroundColor) : colorOrWhite(light.backgroundColor)),
            darkSecondary: Color(hex: hasDarkBlock ? colorOrBlack(dark?.cardColor) : colorOrBlack(light.cardColor))
        )

        // 背景图片（来自 light/theme_bg.img，走标准背景处理管道）
        if light.backgroundImage != nil {
            let bgImgURL = extractedDir.appendingPathComponent("light/theme_bg.img")
            if let bgData = try? Data(contentsOf: bgImgURL), !bgData.isEmpty,
               let bgImage = UIImage(data: bgData) {
                defaultBg.backgroundImageData = AppThemeManager.processBackgroundImage(bgImage)
                defaultBg.backgroundImageOpacity = 0.3
            }
        }

        // 深色模式背景图片（来自 dark/theme_bg.img）
        if hasDarkBlock, dark?.backgroundImage != nil {
            let darkBgImgURL = extractedDir.appendingPathComponent("dark/theme_bg.img")
            if let bgData = try? Data(contentsOf: darkBgImgURL), !bgData.isEmpty,
               let bgImage = UIImage(data: bgData) {
                defaultBg.darkBackgroundImageData = AppThemeManager.processBackgroundImage(bgImage)
                defaultBg.darkBackgroundImageOpacity = 0.3
            }
        }

        // ---- Tab 图标 ----
        var tabIcons = defaultTabIconSet()
        var selectedTabIcons = defaultTabIconSet()

        // 浅色模式图标
        if let navbarPackId = light.navbarPackId {
            if let iconDir = resolveRedAssetDir(extractedDir, "navbar_pack", navbarPackId) {
                loadTabIcons(from: iconDir, into: &tabIcons, selectedInto: &selectedTabIcons)
            }
        }

        // 深色模式图标（若 dark.navbarPackId 与 light 不同，则单独加载）
        var darkTabIcons: TabIconSet? = nil
        var darkSelectedTabIcons: TabIconSet? = nil
        if hasDarkBlock, let darkNavId = dark?.navbarPackId, darkNavId != light.navbarPackId {
            var dTabs = defaultTabIconSet()
            var dSelTabs = defaultTabIconSet()
            if let darkIconDir = resolveRedAssetDir(extractedDir, "navbar_pack", darkNavId) {
                loadTabIcons(from: darkIconDir, into: &dTabs, selectedInto: &dSelTabs)
                darkTabIcons = dTabs
                darkSelectedTabIcons = dSelTabs
            }
        }

        // ---- 封面图片 ----
        func loadCoverImages(coverGalleryId: String) -> [Data] {
            let coverDir = extractedDir.appendingPathComponent("cover_gallery/\(coverGalleryId)")
            var resolvedCoverDir: URL? = coverDir
            if !FileManager.default.fileExists(atPath: coverDir.path) {
                resolvedCoverDir = findUUIDSubdirectory(in: extractedDir.appendingPathComponent("cover_gallery"))
            }

            guard let resolvedCoverDir, FileManager.default.fileExists(atPath: resolvedCoverDir.path) else {
                return []
            }
            // 按文件名排序收集所有 jpg/png
            let files = (try? FileManager.default.contentsOfDirectory(at: resolvedCoverDir,
                includingPropertiesForKeys: nil)) ?? []
            let imageFiles = files
                .filter {
                    let ext = $0.pathExtension.lowercased()
                    return ext == "jpg" || ext == "jpeg" || ext == "png"
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            var results: [Data] = []
            for file in imageFiles {
                if let data = try? Data(contentsOf: file), !data.isEmpty,
                   let coverImage = UIImage(data: data),
                   let processed = AppThemeManager.processCoverImage(coverImage) {
                    results.append(processed)
                }
            }
            return results
        }

        let coverImageDatas: [Data] = light.coverGalleryId.map(loadCoverImages) ?? []
        let darkCoverImageDatas: [Data]
        if let darkGalleryId = dark?.coverGalleryId,
           hasDarkBlock,
           darkGalleryId != light.coverGalleryId {
            darkCoverImageDatas = loadCoverImages(coverGalleryId: darkGalleryId)
        } else {
            darkCoverImageDatas = []
        }

        // ---- 启动图（custom_splash/{uuid}/）----
        func loadSplashImages(customSplashId: String) -> (datas: [Data], enabled: Bool, duration: Double) {
            let splashDir = extractedDir.appendingPathComponent("custom_splash/\(customSplashId)")
            var resolvedSplashDir: URL? = splashDir
            if !FileManager.default.fileExists(atPath: splashDir.path) {
                resolvedSplashDir = findUUIDSubdirectory(in: extractedDir.appendingPathComponent("custom_splash"))
            }

            guard let resolvedSplashDir, FileManager.default.fileExists(atPath: resolvedSplashDir.path) else {
                return ([], false, 2.0)
            }

            let files = (try? FileManager.default.contentsOfDirectory(at: resolvedSplashDir,
                includingPropertiesForKeys: nil)) ?? []
            let imageFiles = files
                .filter {
                    let ext = $0.pathExtension.lowercased()
                    return ext == "jpg" || ext == "jpeg" || ext == "png"
                }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            var datas: [Data] = []
            for file in imageFiles {
                if let data = try? Data(contentsOf: file), !data.isEmpty,
                   let splashImage = UIImage(data: data),
                   let processed = AppThemeManager.processBackgroundImage(splashImage) {
                    datas.append(processed)
                }
            }

            var enabled = false
            var duration = 2.0
            if let metaData = try? Data(contentsOf: resolvedSplashDir.appendingPathComponent("meta.json")),
               let meta = try? JSONDecoder().decode(RedSplashMeta.self, from: metaData) {
                if let ms = meta.fixedDurationMs {
                    duration = min(6.0, max(0.25, Double(ms) / 1000.0))
                }
                enabled = meta.enabled ?? true
            } else if !datas.isEmpty {
                enabled = true
            }
            return (datas, enabled, duration)
        }

        let splashResult = light.customSplashId.map(loadSplashImages)
        let splashImageDatas = splashResult?.datas ?? []
        let splashEnabled = splashResult?.enabled ?? false
        let splashDuration = splashResult?.duration ?? 2.0

        let darkSplashResult: (datas: [Data], enabled: Bool, duration: Double)?
        if let darkSplashId = dark?.customSplashId,
           hasDarkBlock,
           darkSplashId != light.customSplashId {
            darkSplashResult = loadSplashImages(customSplashId: darkSplashId)
        } else {
            darkSplashResult = nil
        }

        // ---- 构建 AppTheme ----
        var theme = AppTheme(
            id: themeId,
            name: redTheme.name,
            isBuiltIn: false,
            accentColorHex: accentColorHex,
            darkAccentColorHex: darkAccentColorHex,
            primaryTextColorHex: primaryTextColorHex,
            secondaryTextColorHex: secondaryTextColorHex,
            tertiaryTextColorHex: tertiaryTextColorHex,
            darkPrimaryTextColorHex: darkPrimaryTextColorHex,
            darkSecondaryTextColorHex: darkSecondaryTextColorHex,
            darkTertiaryTextColorHex: darkTertiaryTextColorHex,
            fontFamily: nil,
            tabIcons: tabIcons,
            selectedTabIcons: selectedTabIcons,
            darkTabIcons: darkTabIcons,
            darkSelectedTabIcons: darkSelectedTabIcons,
            tabIconSize: nil,
            bookshelfHeaderStyle: .groupSearch,
            disableGlassEffect: false,
            glowIntensity: 0.6,
            defaultBackground: defaultBg,
            tabBackgrounds: [:],
            forceDefaultCover: false,
            appIconName: nil
        )
        theme.coverImageDatas = coverImageDatas
        theme.darkCoverImageDatas = darkCoverImageDatas
        theme.readerToolbarIcons = nil
        theme.darkReaderToolbarIcons = nil
        // 导入启动图：沿用 meta.json 的启用状态与时长，轮换用默认（随机）
        if !splashImageDatas.isEmpty {
            theme.splashImageDatas = splashImageDatas
            theme.splashEnabled = splashEnabled
            theme.splashDuration = splashDuration
        }
        if let darkResult = darkSplashResult, !darkResult.datas.isEmpty {
            theme.darkSplashImageDatas = darkResult.datas
        }
        return theme
    }

    // MARK: - 阅读主题（Reader Schema）转换

    /// .red reader_schema 中的 layoutConfig JSON 字符串解析体
    struct RedColorSchema: Codable {
        let backgroundColor: String?
        let textColor: String?
    }

    struct RedLayoutConfig: Codable {
        let fontSize: Double?
        let fontBold: Double?
        let textFontWeight: Double?
        let lineSpacing: Double?
        let paragraphSpacing: Double?
        let letterSpacing: Double?
        let paddingLeft: Double?
        let paddingRight: Double?
        let paragraphIndent: String?       // "none" / "single" / "double"
        let textJustificationMode: String? // "all" / "left" / "center"
        let useTopSafeArea: Bool?
        let useBottomSafeArea: Bool?
        let titleAlign: String?           // "center" / "defaults" / …
        let titleFontSizeDiff: Double?
        let txtTitleFontSizeDiff: Double?
        let titleBoldEnabled: Bool?
        let titlePaddingBottom: Double?
        let titleMarginTop: Double?
        let headerPaddingTop: Double?
        let headerPaddingBottom: Double?
        let footerPaddingTop: Double?
        let footerPaddingBottom: Double?
        let doublePageType: String?
        let doublePageGap: Double?
        let contentPaddingTop: Double?
        let contentPaddingBottom: Double?
        let lightColorSchema: RedColorSchema?
        let darkColorSchema: RedColorSchema?
    }

    /// 从 .red reader_schema 转换为 cayReader ReaderTheme
    /// - Parameters:
    ///   - isDark: true 时使用 dark.readerColorSchemaId 并标记主题为深色
    static func convertReaderSchema(redTheme: RedThemeJSON, extractedDir: URL, isDark: Bool = false) throws -> ReaderTheme? {
        // 1. 查找 reader_schema 目录和 schema.json
        let readerSchemaId: String?
        if isDark {
            readerSchemaId = redTheme.dark?.readerColorSchemaId
        } else {
            readerSchemaId = redTheme.light.readerColorSchemaId
        }
        guard let schemaId = readerSchemaId else { return nil }
        var schemaDir = extractedDir.appendingPathComponent("reader_schema/\(schemaId)")
        if !FileManager.default.fileExists(atPath: schemaDir.path) {
            guard let foundDir = findUUIDSubdirectory(in: extractedDir.appendingPathComponent("reader_schema")),
                  FileManager.default.fileExists(atPath: foundDir.path) else { return nil }
            schemaDir = foundDir
        }

        let schemaURL = schemaDir.appendingPathComponent("schema.json")
        guard let schemaData = try? Data(contentsOf: schemaURL),
              let schema = try? JSONDecoder().decode(RedReaderSchema.self, from: schemaData) else { return nil }

        // 2. 解析 layoutConfig JSON
        var layoutConfig: RedLayoutConfig?
        if let lcString = schema.layoutConfig,
           let lcData = lcString.data(using: .utf8) {
            layoutConfig = try? JSONDecoder().decode(RedLayoutConfig.self, from: lcData)
        }

        // 3. 颜色映射：优先使用 layoutConfig 内嵌的 lightColorSchema/darkColorSchema，
        //    其次回退到 schema 顶层字段
        let effectiveColorSchema: RedColorSchema?
        if isDark {
            effectiveColorSchema = layoutConfig?.darkColorSchema
        } else {
            effectiveColorSchema = layoutConfig?.lightColorSchema
        }
        let textColorHex = aarrggbbToRRGGBB(
            effectiveColorSchema?.textColor ?? schema.textColor
        ) ?? (isDark ? "C8C8C8" : "000000")
        let backgroundColorHex = aarrggbbToRRGGBB(
            effectiveColorSchema?.backgroundColor ?? schema.backgroundColor
        ) ?? (isDark ? "1C1C1E" : "FFFFFF")

        // 4. 段落缩进转换
        let textIndent: Int?
        switch layoutConfig?.paragraphIndent {
        case "none": textIndent = 0
        case "single": textIndent = 1
        case "double": textIndent = 2
        default: textIndent = nil
        }

        // 5. 标题对齐 → textAlignmentRaw
        let textAlignmentRaw: String?
        switch layoutConfig?.textJustificationMode {
        case "all": textAlignmentRaw = "justified"
        case "left": textAlignmentRaw = "left"
        case "center": textAlignmentRaw = "center"
        default: textAlignmentRaw = nil
        }

        // 6. 背景图（reader_schema/bg.img）
        var backgroundImageName: String? = nil
        let bgImgURL = schemaDir.appendingPathComponent("bg.img")
        if let bgData = try? Data(contentsOf: bgImgURL), !bgData.isEmpty {
            let ext = imageExtension(for: bgData)
            let targetName = "bg_red_\(UUID().uuidString.prefix(8)).\(ext)"
            let targetURL = ReadingSettings.backgroundImagesDirectory.appendingPathComponent(targetName)
            try? FileManager.default.createDirectory(at: ReadingSettings.backgroundImagesDirectory, withIntermediateDirectories: true)
            try? bgData.write(to: targetURL)
            backgroundImageName = targetName
        }

        // 7. 构建 ReaderTheme（基本字段走 init，布局字段后续赋值）
        let themeName = isDark ? "\(schema.name) 深色" : schema.name
        var theme = ReaderTheme(
            id: "red_\(UUID().uuidString.prefix(8))",
            name: themeName,
            textColorHex: textColorHex,
            backgroundColorHex: backgroundColorHex,
            backgroundImageName: backgroundImageName,
            isDark: isDark,
            isBuiltIn: false
        )
        theme.fontSize = layoutConfig?.fontSize.map { CGFloat($0) }
        theme.fontFamily = nil  // .red 字体为 hash 无法解析，使用系统默认
        theme.isBold = (layoutConfig?.fontBold ?? 0) > 0 ? true : nil
        // 字重不导入：Red App 的字重值与 cayReader 语义不同，导入会导致 100% 默认值被覆盖
        theme.lineSpacing = layoutConfig?.lineSpacing.map { CGFloat($0) }
        theme.paragraphSpacing = layoutConfig?.paragraphSpacing.map { CGFloat($0) }
        theme.leftPageMargin = layoutConfig?.paddingLeft.map { CGFloat($0) }
        theme.rightPageMargin = layoutConfig?.paddingRight.map { CGFloat($0) }
        theme.textIndent = textIndent
        theme.letterSpacing = layoutConfig?.letterSpacing.map { CGFloat($0) }
        theme.textAlignmentRaw = textAlignmentRaw
        theme.topInsetExtra = (layoutConfig?.useTopSafeArea == true) ? 0 : 20
        theme.bottomInsetExtra = (layoutConfig?.useBottomSafeArea == true) ? 0 : 20
        return theme
    }
}

// MARK: - reader_schema Codable Model

private struct RedReaderSchema: Codable {
    let name: String
    let textColor: String
    let backgroundColor: String
    let layoutConfig: String?
}
