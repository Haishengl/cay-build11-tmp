import SwiftUI
import UIKit

// MARK: - Tab 页面枚举

enum TabPage: String, Codable, CaseIterable, Hashable {
    case bookshelf
    case explore
    case search
    case stats
    case settings
    
    var displayName: String {
        switch self {
        case .bookshelf: "书架"
        case .explore: "书签"
        case .search: "搜索"
        case .stats: "统计"
        case .settings: "设置"
        }
    }
    
    var defaultSFSymbol: String {
        switch self {
        case .bookshelf: "books.vertical"
        case .explore: "safari"
        case .search: "magnifyingglass"
        case .stats: "chart.bar.fill"
        case .settings: "gearshape"
        }
    }
}

// MARK: - 书架顶部样式

enum BookshelfHeaderStyle: String, Codable, CaseIterable, Hashable {
    case groupSearch
    case librarySearch
    case continueReading
    case none

    var displayName: String {
        switch self {
        case .groupSearch: "分组与搜索"
        case .librarySearch: "书库与搜索页"
        case .continueReading: "继续阅读"
        case .none: "无内容"
        }
    }

    var description: String {
        switch self {
        case .groupSearch: "显示当前分组标题、玻璃搜索栏和统一书架操作菜单"
        case .librarySearch: "显示原来的书库标题和系统搜索页"
        case .continueReading: "在书架顶部用之前读过样式展示 4 本书"
        case .none: "不显示书架顶部内容"
        }
    }
}

// MARK: - 书架布局

enum BookshelfGridColumnSetting {
    static let defaultValue = 3
    static let supportedRange = 2...6

    static func sanitize(_ value: Int) -> Int {
        supportedRange.contains(value) ? value : defaultValue
    }
}

enum BookshelfListCardSizing {
    static let defaultHeight: CGFloat = 146
    static let heightRange: ClosedRange<CGFloat> = 100...146

    static func clampedHeight(_ height: CGFloat) -> CGFloat {
        guard height.isFinite else { return defaultHeight }
        return min(max(height, heightRange.lowerBound), heightRange.upperBound)
    }
}

enum BookshelfTagTextColorMode: String, Codable, CaseIterable, Hashable {
    case colorful
    case text
    case custom

    var displayName: String {
        switch self {
        case .colorful: "彩色"
        case .text: "文字色"
        case .custom: "自定义"
        }
    }
}

// MARK: - 启动图轮换方式

enum SplashRotation: String, Codable, CaseIterable, Hashable {
    case sequential
    case random

    var displayName: String {
        switch self {
        case .sequential: "顺序"
        case .random: "随机"
        }
    }
}

// MARK: - Tab 图标

enum TabIconType: String, Codable, Equatable {
    case sfSymbol
    case custom
}

struct TabIcon: Equatable {
    var type: TabIconType
    var sfSymbolName: String?
    var imageFileName: String?  // 相对路径，如 "icons/tab_bookshelf.png"
    var imageData: Data?        // 运行时数据，不参与 JSON 编码
    
    static func sfSymbol(_ name: String) -> TabIcon {
        TabIcon(type: .sfSymbol, sfSymbolName: name)
    }
    
    static func custom(imageData: Data) -> TabIcon {
        TabIcon(type: .custom, imageData: imageData)
    }
    
    static func == (lhs: TabIcon, rhs: TabIcon) -> Bool {
        lhs.type == rhs.type && lhs.sfSymbolName == rhs.sfSymbolName && lhs.imageFileName == rhs.imageFileName && lhs.imageData == rhs.imageData
    }
}

extension TabIcon: Codable {
    enum CodingKeys: String, CodingKey {
        case type, sfSymbolName, imageFileName
        case imageData // 仅用于迁移读取旧格式
    }
    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(TabIconType.self, forKey: .type)
        sfSymbolName = try c.decodeIfPresent(String.self, forKey: .sfSymbolName)
        imageFileName = try c.decodeIfPresent(String.self, forKey: .imageFileName)
        // 迁移：读取旧格式中内联的 imageData
        if imageFileName == nil, let data = try? c.decodeIfPresent(Data.self, forKey: .imageData) {
            imageData = data
        }
    }
    
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(sfSymbolName, forKey: .sfSymbolName)
        try c.encodeIfPresent(imageFileName, forKey: .imageFileName)
        // imageData 不编码到 JSON，由 ThemeFileManager 写入文件
    }
    
    /// 生成适用于 Tab 的 Image
    /// - Parameter size: 图标大小（pt），默认 28
    @MainActor
    func tabImage(size: CGFloat = 28, displayScale: CGFloat) -> Image {
        switch type {
        case .sfSymbol:
            return Image(systemName: sfSymbolName ?? "questionmark")
        case .custom:
            if let data = imageData, let uiImage = UIImage(data: data) {
                let pointSize = CGSize(width: size, height: size)
                let format = UIGraphicsImageRendererFormat()
                format.scale = displayScale
                let renderer = UIGraphicsImageRenderer(size: pointSize, format: format)
                let resized = renderer.image { _ in
                    uiImage.draw(in: CGRect(origin: .zero, size: pointSize))
                }
                // alwaysOriginal: 保持图片原始颜色和透明度，不被 tint color 着色
                return Image(uiImage: resized.withRenderingMode(.alwaysOriginal))
            }
            return Image(systemName: "questionmark")
        }
    }
}

// MARK: - Tab 图标集

struct TabIconSet: Codable, Equatable {
    // TabIcon 的 imageData 不参与 Codable，由 ThemeFileManager 管理
    var bookshelf: TabIcon
    var explore: TabIcon
    var search: TabIcon
    var stats: TabIcon
    var settings: TabIcon
    
    subscript(tab: TabPage) -> TabIcon {
        get {
            switch tab {
            case .bookshelf: bookshelf
            case .explore: explore
            case .search: search
            case .stats: stats
            case .settings: settings
            }
        }
        set {
            switch tab {
            case .bookshelf: bookshelf = newValue
            case .explore: explore = newValue
            case .search: search = newValue
            case .stats: stats = newValue
            case .settings: settings = newValue
            }
        }
    }
    
    static let `default` = TabIconSet(
        bookshelf: .sfSymbol("books.vertical"),
        explore: .sfSymbol("safari"),
        search: .sfSymbol("magnifyingglass"),
        stats: .sfSymbol("chart.bar.fill"),
        settings: .sfSymbol("gearshape")
    )
}

extension TabIconSet {
    private enum CodingKeys: String, CodingKey {
        case bookshelf, explore, search, stats, settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookshelf = try c.decode(TabIcon.self, forKey: .bookshelf)
        explore = try c.decode(TabIcon.self, forKey: .explore)
        search = try c.decode(TabIcon.self, forKey: .search)
        stats = try c.decode(TabIcon.self, forKey: .stats)
        settings = try c.decode(TabIcon.self, forKey: .settings)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bookshelf, forKey: .bookshelf)
        try c.encode(explore, forKey: .explore)
        try c.encode(search, forKey: .search)
        try c.encode(stats, forKey: .stats)
        try c.encode(settings, forKey: .settings)
    }
}

// MARK: - 阅读工具栏按钮枚举

enum ReaderToolbarButton: String, Codable, CaseIterable, Hashable {
    case chapterList
    case speech
    case search
    case settings
    
    var displayName: String {
        switch self {
        case .chapterList: "目录"
        case .speech: "朗读"
        case .search: "搜索"
        case .settings: "设置"
        }
    }
    
    var defaultSFSymbol: String {
        switch self {
        case .chapterList: "list.bullet"
        case .speech: "speaker.wave.2"
        case .search: "magnifyingglass"
        case .settings: "textformat.size"
        }
    }
}

// MARK: - 阅读工具栏图标集

struct ReaderToolbarIconSet: Codable, Equatable {
    var chapterList: TabIcon
    var speech: TabIcon
    var search: TabIcon
    var settings: TabIcon
    
    subscript(button: ReaderToolbarButton) -> TabIcon {
        get {
            switch button {
            case .chapterList: chapterList
            case .speech: speech
            case .search: search
            case .settings: settings
            }
        }
        set {
            switch button {
            case .chapterList: chapterList = newValue
            case .speech: speech = newValue
            case .search: search = newValue
            case .settings: settings = newValue
            }
        }
    }
    
    static let `default` = ReaderToolbarIconSet(
        chapterList: .sfSymbol("list.bullet"),
        speech: .sfSymbol("speaker.wave.2"),
        search: .sfSymbol("magnifyingglass"),
        settings: .sfSymbol("textformat.size")
    )
}

// MARK: - Tab 页面背景

struct TabBackground: Equatable {
    var lightPrimaryColorHex: String
    var lightSecondaryColorHex: String
    var darkPrimaryColorHex: String
    var darkSecondaryColorHex: String
    
    /// 亮色模式背景图文件名（相对主题目录）
    var backgroundImageFile: String?
    var backgroundImageOpacity: Double
    
    /// 深色模式背景图文件名
    var darkBackgroundImageFile: String?
    var darkBackgroundImageOpacity: Double
    
    /// 运行时图片数据（不参与 JSON 编码）
    var backgroundImageData: Data?
    var darkBackgroundImageData: Data?
    
    var lightPrimaryColor: Color { Color(hex: lightPrimaryColorHex) }
    var lightSecondaryColor: Color { Color(hex: lightSecondaryColorHex) }
    var darkPrimaryColor: Color { Color(hex: darkPrimaryColorHex) }
    var darkSecondaryColor: Color { Color(hex: darkSecondaryColorHex) }
    
    init(
        lightPrimary: Color, lightSecondary: Color,
        darkPrimary: Color, darkSecondary: Color,
        backgroundImageData: Data? = nil, backgroundImageOpacity: Double = 0.3,
        darkBackgroundImageData: Data? = nil, darkBackgroundImageOpacity: Double = 0.3
    ) {
        self.lightPrimaryColorHex = lightPrimary.toHex()
        self.lightSecondaryColorHex = lightSecondary.toHex()
        self.darkPrimaryColorHex = darkPrimary.toHex()
        self.darkSecondaryColorHex = darkSecondary.toHex()
        self.backgroundImageOpacity = backgroundImageOpacity
        self.darkBackgroundImageOpacity = darkBackgroundImageOpacity
        self.backgroundImageData = backgroundImageData
        self.darkBackgroundImageData = darkBackgroundImageData
    }
    
    /// 解码亮色背景图
    func decodedBackgroundImage() -> UIImage? {
        guard let data = backgroundImageData else { return nil }
        return UIImage(data: data)
    }
    
    /// 解码深色背景图
    func decodedDarkBackgroundImage() -> UIImage? {
        guard let data = darkBackgroundImageData else { return nil }
        return UIImage(data: data)
    }
    
    /// 是否有亮色背景图
    var hasBackgroundImage: Bool { backgroundImageData != nil || backgroundImageFile != nil }
    /// 是否有深色背景图
    var hasDarkBackgroundImage: Bool { darkBackgroundImageData != nil || darkBackgroundImageFile != nil }
    
    static func == (lhs: TabBackground, rhs: TabBackground) -> Bool {
        lhs.lightPrimaryColorHex == rhs.lightPrimaryColorHex &&
        lhs.lightSecondaryColorHex == rhs.lightSecondaryColorHex &&
        lhs.darkPrimaryColorHex == rhs.darkPrimaryColorHex &&
        lhs.darkSecondaryColorHex == rhs.darkSecondaryColorHex &&
        lhs.backgroundImageFile == rhs.backgroundImageFile &&
        lhs.backgroundImageOpacity == rhs.backgroundImageOpacity &&
        lhs.darkBackgroundImageFile == rhs.darkBackgroundImageFile &&
        lhs.darkBackgroundImageOpacity == rhs.darkBackgroundImageOpacity &&
        lhs.backgroundImageData == rhs.backgroundImageData &&
        lhs.darkBackgroundImageData == rhs.darkBackgroundImageData
    }
}

extension TabBackground: Codable {
    enum CodingKeys: String, CodingKey {
        case lightPrimaryColorHex, lightSecondaryColorHex
        case darkPrimaryColorHex, darkSecondaryColorHex
        case backgroundImageFile, backgroundImageOpacity
        case darkBackgroundImageFile, darkBackgroundImageOpacity
        // 迁移用
        case backgroundImageBase64, darkBackgroundImageBase64
    }
    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lightPrimaryColorHex = try c.decode(String.self, forKey: .lightPrimaryColorHex)
        lightSecondaryColorHex = try c.decode(String.self, forKey: .lightSecondaryColorHex)
        darkPrimaryColorHex = try c.decode(String.self, forKey: .darkPrimaryColorHex)
        darkSecondaryColorHex = try c.decode(String.self, forKey: .darkSecondaryColorHex)
        backgroundImageFile = try c.decodeIfPresent(String.self, forKey: .backgroundImageFile)
        backgroundImageOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundImageOpacity) ?? 0.3
        darkBackgroundImageFile = try c.decodeIfPresent(String.self, forKey: .darkBackgroundImageFile)
        darkBackgroundImageOpacity = try c.decodeIfPresent(Double.self, forKey: .darkBackgroundImageOpacity) ?? 0.3
        // 迁移：读取旧格式 base64
        if backgroundImageFile == nil, let base64 = try? c.decodeIfPresent(String.self, forKey: .backgroundImageBase64) {
            backgroundImageData = Data(base64Encoded: base64)
        }
        if darkBackgroundImageFile == nil, let base64 = try? c.decodeIfPresent(String.self, forKey: .darkBackgroundImageBase64) {
            darkBackgroundImageData = Data(base64Encoded: base64)
        }
    }
    
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lightPrimaryColorHex, forKey: .lightPrimaryColorHex)
        try c.encode(lightSecondaryColorHex, forKey: .lightSecondaryColorHex)
        try c.encode(darkPrimaryColorHex, forKey: .darkPrimaryColorHex)
        try c.encode(darkSecondaryColorHex, forKey: .darkSecondaryColorHex)
        try c.encodeIfPresent(backgroundImageFile, forKey: .backgroundImageFile)
        try c.encode(backgroundImageOpacity, forKey: .backgroundImageOpacity)
        try c.encodeIfPresent(darkBackgroundImageFile, forKey: .darkBackgroundImageFile)
        try c.encode(darkBackgroundImageOpacity, forKey: .darkBackgroundImageOpacity)
        // backgroundImageData / darkBackgroundImageData 不编码，由 ThemeFileManager 写入文件
    }
}

// MARK: - App 主题卡片背景

enum AppThemeCardBackgroundImageMode: String, Codable, CaseIterable, Identifiable {
    case nineSlice
    case stretch
    case cover

    var id: String { rawValue }
}

struct AppThemeCardBackground: Codable, Equatable {
    static let defaultCornerRadius: CGFloat = 14
    static let cornerRadiusRange: ClosedRange<CGFloat> = 0...32
    static let defaultBackgroundOpacity: Double = 0.85
    static let backgroundOpacityRange: ClosedRange<Double> = 0...1
    static let defaultBorderOpacity: Double = 1
    static let borderOpacityRange: ClosedRange<Double> = 0...1
    static let defaultBorderWidth: CGFloat = 0.7
    static let borderWidthRange: ClosedRange<CGFloat> = 0...8
    static let defaultLightBackgroundColorHex = "FFFFFF"
    static let defaultDarkBackgroundColorHex = "1C1C1E"
    static let defaultLightBorderColorHex = "E5E5EA"
    static let defaultDarkBorderColorHex = "38383A"

    var isEnabled: Bool
    var backgroundImageFile: String?
    var darkBackgroundImageFile: String?
    var lightLayout: HighlightBackgroundImageLayout
    var darkLayout: HighlightBackgroundImageLayout
    var lightImageMode: AppThemeCardBackgroundImageMode
    var darkImageMode: AppThemeCardBackgroundImageMode
    var cornerRadius: CGFloat
    var lightBackgroundColorHex: String
    var darkBackgroundColorHex: String
    var backgroundOpacity: Double
    var lightBorderColorHex: String
    var darkBorderColorHex: String
    var borderOpacity: Double
    var borderWidth: CGFloat

    /// 运行时图片数据（不参与 JSON 编码）
    var backgroundImageData: Data?
    var darkBackgroundImageData: Data?

    static let `default` = AppThemeCardBackground()

    init(
        isEnabled: Bool = false,
        backgroundImageFile: String? = nil,
        darkBackgroundImageFile: String? = nil,
        lightLayout: HighlightBackgroundImageLayout = .default,
        darkLayout: HighlightBackgroundImageLayout = .default,
        lightImageMode: AppThemeCardBackgroundImageMode = .nineSlice,
        darkImageMode: AppThemeCardBackgroundImageMode = .nineSlice,
        cornerRadius: CGFloat = AppThemeCardBackground.defaultCornerRadius,
        lightBackgroundColorHex: String = AppThemeCardBackground.defaultLightBackgroundColorHex,
        darkBackgroundColorHex: String = AppThemeCardBackground.defaultDarkBackgroundColorHex,
        backgroundOpacity: Double = AppThemeCardBackground.defaultBackgroundOpacity,
        lightBorderColorHex: String = AppThemeCardBackground.defaultLightBorderColorHex,
        darkBorderColorHex: String = AppThemeCardBackground.defaultDarkBorderColorHex,
        borderOpacity: Double = AppThemeCardBackground.defaultBorderOpacity,
        borderWidth: CGFloat = AppThemeCardBackground.defaultBorderWidth,
        backgroundImageData: Data? = nil,
        darkBackgroundImageData: Data? = nil
    ) {
        self.isEnabled = isEnabled
        self.backgroundImageFile = backgroundImageFile
        self.darkBackgroundImageFile = darkBackgroundImageFile
        self.lightLayout = lightLayout
        self.darkLayout = darkLayout
        self.lightImageMode = lightImageMode
        self.darkImageMode = darkImageMode
        self.cornerRadius = cornerRadius
        self.lightBackgroundColorHex = lightBackgroundColorHex
        self.darkBackgroundColorHex = darkBackgroundColorHex
        self.backgroundOpacity = backgroundOpacity
        self.lightBorderColorHex = lightBorderColorHex
        self.darkBorderColorHex = darkBorderColorHex
        self.borderOpacity = borderOpacity
        self.borderWidth = borderWidth
        self.backgroundImageData = backgroundImageData
        self.darkBackgroundImageData = darkBackgroundImageData
    }

    var clampedCornerRadius: CGFloat {
        guard cornerRadius.isFinite else { return Self.defaultCornerRadius }
        return min(max(cornerRadius, Self.cornerRadiusRange.lowerBound), Self.cornerRadiusRange.upperBound)
    }

    var clampedBackgroundOpacity: Double {
        guard backgroundOpacity.isFinite else { return Self.defaultBackgroundOpacity }
        return min(max(backgroundOpacity, Self.backgroundOpacityRange.lowerBound), Self.backgroundOpacityRange.upperBound)
    }

    var clampedBorderWidth: CGFloat {
        guard borderWidth.isFinite else { return Self.defaultBorderWidth }
        return min(max(borderWidth, Self.borderWidthRange.lowerBound), Self.borderWidthRange.upperBound)
    }

    var clampedBorderOpacity: Double {
        guard borderOpacity.isFinite else { return Self.defaultBorderOpacity }
        return min(max(borderOpacity, Self.borderOpacityRange.lowerBound), Self.borderOpacityRange.upperBound)
    }

    func backgroundColor(for colorScheme: ColorScheme) -> Color {
        Color(hex: colorScheme == .dark ? darkBackgroundColorHex : lightBackgroundColorHex)
    }

    func borderColor(for colorScheme: ColorScheme) -> Color {
        Color(hex: colorScheme == .dark ? darkBorderColorHex : lightBorderColorHex)
    }

    var hasBackgroundImage: Bool {
        backgroundImageData != nil || backgroundImageFile != nil
    }

    var hasDarkBackgroundImage: Bool {
        darkBackgroundImageData != nil || darkBackgroundImageFile != nil
    }

    func imageData(for colorScheme: ColorScheme) -> Data? {
        if colorScheme == .dark {
            return darkBackgroundImageData ?? backgroundImageData
        }
        return backgroundImageData
    }

    func decodedImage(for colorScheme: ColorScheme) -> UIImage? {
        guard let data = imageData(for: colorScheme) else { return nil }
        return UIImage(data: data)
    }

    func layout(for colorScheme: ColorScheme) -> HighlightBackgroundImageLayout {
        if colorScheme == .dark, hasDarkBackgroundImage {
            return darkLayout
        }
        return lightLayout
    }

    func imageMode(for colorScheme: ColorScheme) -> AppThemeCardBackgroundImageMode {
        if colorScheme == .dark, hasDarkBackgroundImage {
            return darkImageMode
        }
        return lightImageMode
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case backgroundImageFile
        case darkBackgroundImageFile
        case lightLayout
        case darkLayout
        case lightImageMode
        case darkImageMode
        case cornerRadius
        case lightBackgroundColorHex
        case darkBackgroundColorHex
        case backgroundOpacity
        case lightBorderColorHex
        case darkBorderColorHex
        case borderOpacity
        case borderWidth
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        backgroundImageFile = try c.decodeIfPresent(String.self, forKey: .backgroundImageFile)
        darkBackgroundImageFile = try c.decodeIfPresent(String.self, forKey: .darkBackgroundImageFile)
        lightLayout = try c.decodeIfPresent(HighlightBackgroundImageLayout.self, forKey: .lightLayout) ?? .default
        darkLayout = try c.decodeIfPresent(HighlightBackgroundImageLayout.self, forKey: .darkLayout) ?? .default
        lightImageMode = try c.decodeIfPresent(AppThemeCardBackgroundImageMode.self, forKey: .lightImageMode) ?? .nineSlice
        darkImageMode = try c.decodeIfPresent(AppThemeCardBackgroundImageMode.self, forKey: .darkImageMode) ?? .nineSlice
        cornerRadius = try c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius) ?? Self.defaultCornerRadius
        lightBackgroundColorHex = try c.decodeIfPresent(String.self, forKey: .lightBackgroundColorHex) ?? Self.defaultLightBackgroundColorHex
        darkBackgroundColorHex = try c.decodeIfPresent(String.self, forKey: .darkBackgroundColorHex) ?? Self.defaultDarkBackgroundColorHex
        backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? Self.defaultBackgroundOpacity
        lightBorderColorHex = try c.decodeIfPresent(String.self, forKey: .lightBorderColorHex) ?? Self.defaultLightBorderColorHex
        darkBorderColorHex = try c.decodeIfPresent(String.self, forKey: .darkBorderColorHex) ?? Self.defaultDarkBorderColorHex
        borderOpacity = try c.decodeIfPresent(Double.self, forKey: .borderOpacity) ?? Self.defaultBorderOpacity
        borderWidth = try c.decodeIfPresent(CGFloat.self, forKey: .borderWidth) ?? Self.defaultBorderWidth
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encodeIfPresent(backgroundImageFile, forKey: .backgroundImageFile)
        try c.encodeIfPresent(darkBackgroundImageFile, forKey: .darkBackgroundImageFile)
        try c.encode(lightLayout, forKey: .lightLayout)
        try c.encode(darkLayout, forKey: .darkLayout)
        try c.encode(lightImageMode, forKey: .lightImageMode)
        try c.encode(darkImageMode, forKey: .darkImageMode)
        try c.encode(cornerRadius, forKey: .cornerRadius)
        try c.encode(lightBackgroundColorHex, forKey: .lightBackgroundColorHex)
        try c.encode(darkBackgroundColorHex, forKey: .darkBackgroundColorHex)
        try c.encode(backgroundOpacity, forKey: .backgroundOpacity)
        try c.encode(lightBorderColorHex, forKey: .lightBorderColorHex)
        try c.encode(darkBorderColorHex, forKey: .darkBorderColorHex)
        try c.encode(borderOpacity, forKey: .borderOpacity)
        try c.encode(borderWidth, forKey: .borderWidth)
    }
}

// MARK: - App 主题文字色

enum AppThemeTextLevel {
    case primary
    case secondary
    case tertiary
}

// MARK: - App 主题

struct AppTheme: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var isBuiltIn: Bool
    
    /// 强调色（亮色模式）
    var accentColorHex: String
    /// 强调色（深色模式，nil 则跟随亮色）
    var darkAccentColorHex: String?

    /// 三层语义文字色（亮色模式）
    var primaryTextColorHex: String
    var secondaryTextColorHex: String
    var tertiaryTextColorHex: String

    /// 三层语义文字色（深色模式）
    var darkPrimaryTextColorHex: String
    var darkSecondaryTextColorHex: String
    var darkTertiaryTextColorHex: String
    
    /// 全局字体（nil = 系统默认）
    var fontFamily: String?
    
    /// Tab 图标（未选中状态）
    var tabIcons: TabIconSet
    
    /// Tab 图标（选中状态，nil 表示跟随未选中）
    var selectedTabIcons: TabIconSet?
    
    /// Tab 图标（深色模式未选中，nil 表示跟随亮色）
    var darkTabIcons: TabIconSet?
    
    /// Tab 图标（深色模式选中，nil 表示跟随深色未选中 → 亮色选中 → 亮色未选中）
    var darkSelectedTabIcons: TabIconSet?
    
    /// 隐藏 Tab 标签文字
    var hideTabText: Bool?
    
    /// Tab 图标大小（pt），nil 表示使用默认值 28
    var tabIconSize: CGFloat?
    
    /// 使用 iOS 26 原生经典底栏（不使用原生搜索 Tab）
    var useClassicTabBar: Bool = false

    /// 书架顶部区域样式
    var bookshelfHeaderStyle: BookshelfHeaderStyle = .groupSearch

    /// 书架网格布局列数
    var bookshelfGridColumnCount: Int = BookshelfGridColumnSetting.defaultValue

    /// 书架列表卡片高度（pt）
    var bookshelfListCardHeight: CGFloat = BookshelfListCardSizing.defaultHeight

    /// 书架列表卡片是否显示状态标签
    var bookshelfShowsTags: Bool = true

    /// 书籍标签文字配色
    var bookshelfTagTextColorMode: BookshelfTagTextColorMode = .colorful

    /// 书籍标签自定义文字色
    var bookshelfTagCustomTextColorHex: String = AppTheme.defaultBookshelfTagCustomTextColorHex
    
    /// 阅读工具栏图标（亮色未选中状态）
    var readerToolbarIcons: ReaderToolbarIconSet?
    
    /// 阅读工具栏图标（深色模式，nil 表示跟随亮色）
    var darkReaderToolbarIcons: ReaderToolbarIconSet?
    
    /// 阅读工具栏图标大小（pt），nil 表示使用默认值 17
    var readerToolbarIconSize: CGFloat?

    /// 阅读底部工具栏样式；nil 表示不覆盖用户全局阅读设置
    var readerBottomToolbarStyle: ReaderBottomToolbarStyle?
    
    /// 禁用液态玻璃效果
    var disableGlassEffect: Bool
    
    /// 透明模式下启用毛玻璃（ultraThinMaterial）
    var enableFrostedGlass: Bool = false
    
    /// 毛玻璃不透明度 0~1（默认 0.6）
    var frostedGlassOpacity: Double = 0.6
    
    /// 透明模式不透明度 0~1（默认 0，完全透明）
    var transparentModeOpacity: Double = 0

    /// 阅读界面工具栏卡片是否跟随透明模式/毛玻璃
    var readerToolbarCardsFollowAppearance: Bool = false

    /// 进度条是否跟随透明模式/毛玻璃
    var progressBarsFollowAppearance: Bool = false

    /// 通用内容卡片背景图（不作用于设置页 Section/普通列表行）
    var cardBackground: AppThemeCardBackground = .default

    /// 书架列表封面圆角（pt）
    var coverCornerRadius: CGFloat = AppTheme.defaultCoverCornerRadius
    
    /// 光晕强度 0~1
    var glowIntensity: Double
    
    /// 默认背景（未单独设置的 Tab 页使用）
    var defaultBackground: TabBackground
    
    /// 各 Tab 页独立背景（仅覆盖设置的页面，其他用 defaultBackground）
    var tabBackgrounds: [String: TabBackground]
    
    /// 自定义默认封面图文件列表（相对主题目录路径，空数组表示使用系统默认占位图）
    var coverImageFiles: [String] = []
    
    /// 深色模式默认封面图文件列表（空数组表示跟随亮色）
    var darkCoverImageFiles: [String] = []
    
    /// 运行时封面图数据（不参与 JSON 编码，由 ThemeFileManager 管理）
    var coverImageDatas: [Data] = []
    var darkCoverImageDatas: [Data] = []
    
    /// 主题内嵌字体文件列表（相对主题目录路径，如 "fonts/MyFont.ttf"）
    var fontFiles: [String] = []
    
    /// 强制使用默认封面（忽略书籍自带封面）
    var forceDefaultCover: Bool = false
    
    /// 自定义 App 图标名称（nil 表示使用主图标）
    var appIconName: String?

    /// 启动图（开屏图）总开关
    var splashEnabled: Bool = false

    /// 开屏停留时长（秒）
    var splashDuration: Double = 2.0

    /// 启动图轮换方式（多张时）
    var splashRotation: SplashRotation = .random

    /// 启动图文件列表（相对主题目录路径，如 "covers/splash_0.jpg"）
    var splashImageFiles: [String] = []

    /// 深色模式启动图文件列表（空数组表示跟随亮色）
    var darkSplashImageFiles: [String] = []

    /// 运行时启动图数据（不参与 JSON 编码，由 ThemeFileManager 管理）
    var splashImageDatas: [Data] = []
    var darkSplashImageDatas: [Data] = []

    static let defaultLightPrimaryTextColorHex = "111111"
    static let defaultLightSecondaryTextColorHex = "666666"
    static let defaultLightTertiaryTextColorHex = "999999"
    static let defaultDarkPrimaryTextColorHex = "F2F2F2"
    static let defaultDarkSecondaryTextColorHex = "B8B8B8"
    static let defaultDarkTertiaryTextColorHex = "7A7A7A"
    static let defaultBookshelfTagCustomTextColorHex = "007AFF"
    static let defaultCoverCornerRadius: CGFloat = 8
    static let coverCornerRadiusRange: ClosedRange<CGFloat> = 0...32
    
    private enum CodingKeys: String, CodingKey {
        case id, name, isBuiltIn, accentColorHex, darkAccentColorHex, fontFamily
        case primaryTextColorHex, secondaryTextColorHex, tertiaryTextColorHex
        case darkPrimaryTextColorHex, darkSecondaryTextColorHex, darkTertiaryTextColorHex
        case tabIcons, selectedTabIcons, darkTabIcons, darkSelectedTabIcons, hideTabText, tabIconSize, useClassicTabBar
        case bookshelfHeaderStyle, bookshelfGridColumnCount, bookshelfListCardHeight, bookshelfShowsTags
        case bookshelfTagTextColorMode, bookshelfTagCustomTextColorHex
        case readerToolbarIcons, darkReaderToolbarIcons, readerToolbarIconSize
        case readerBottomToolbarStyle = "readerBottomToolbarStyleV2"
        case disableGlassEffect, enableFrostedGlass, frostedGlassOpacity, transparentModeOpacity, readerToolbarCardsFollowAppearance, progressBarsFollowAppearance
        case cardBackground
        case coverCornerRadius
        case glowIntensity, defaultBackground, tabBackgrounds
        case coverImageFiles, darkCoverImageFiles, fontFiles, forceDefaultCover
        case appIconName
        case splashEnabled, splashDuration, splashRotation, splashImageFiles, darkSplashImageFiles
        // 迁移用
        case defaultCoverImages, defaultCoverImageBase64, darkDefaultCoverImages
    }
    
    init(
        id: String, name: String, isBuiltIn: Bool,
        accentColorHex: String, darkAccentColorHex: String? = nil,
        primaryTextColorHex: String = AppTheme.defaultLightPrimaryTextColorHex,
        secondaryTextColorHex: String = AppTheme.defaultLightSecondaryTextColorHex,
        tertiaryTextColorHex: String = AppTheme.defaultLightTertiaryTextColorHex,
        darkPrimaryTextColorHex: String = AppTheme.defaultDarkPrimaryTextColorHex,
        darkSecondaryTextColorHex: String = AppTheme.defaultDarkSecondaryTextColorHex,
        darkTertiaryTextColorHex: String = AppTheme.defaultDarkTertiaryTextColorHex,
        fontFamily: String? = nil,
        tabIcons: TabIconSet, selectedTabIcons: TabIconSet? = nil,
        darkTabIcons: TabIconSet? = nil, darkSelectedTabIcons: TabIconSet? = nil,
        hideTabText: Bool? = nil,
        tabIconSize: CGFloat? = nil,
        useClassicTabBar: Bool = false,
        bookshelfHeaderStyle: BookshelfHeaderStyle = .groupSearch,
        bookshelfGridColumnCount: Int = BookshelfGridColumnSetting.defaultValue,
        bookshelfListCardHeight: CGFloat = BookshelfListCardSizing.defaultHeight,
        bookshelfShowsTags: Bool = true,
        bookshelfTagTextColorMode: BookshelfTagTextColorMode = .colorful,
        bookshelfTagCustomTextColorHex: String = AppTheme.defaultBookshelfTagCustomTextColorHex,
        readerBottomToolbarStyle: ReaderBottomToolbarStyle? = nil,
        disableGlassEffect: Bool, enableFrostedGlass: Bool = false,
        frostedGlassOpacity: Double = 0.6, transparentModeOpacity: Double = 0,
        readerToolbarCardsFollowAppearance: Bool = false,
        progressBarsFollowAppearance: Bool = false,
        cardBackground: AppThemeCardBackground = .default,
        coverCornerRadius: CGFloat = AppTheme.defaultCoverCornerRadius,
        glowIntensity: Double,
        defaultBackground: TabBackground,
        tabBackgrounds: [String: TabBackground],
        forceDefaultCover: Bool = false,
        appIconName: String? = nil
    ) {
        self.id = id; self.name = name; self.isBuiltIn = isBuiltIn
        self.accentColorHex = accentColorHex; self.darkAccentColorHex = darkAccentColorHex
        self.primaryTextColorHex = Self.normalizedTextColorHex(primaryTextColorHex, fallback: Self.defaultLightPrimaryTextColorHex)
        self.secondaryTextColorHex = Self.normalizedTextColorHex(secondaryTextColorHex, fallback: Self.defaultLightSecondaryTextColorHex)
        self.tertiaryTextColorHex = Self.normalizedTextColorHex(tertiaryTextColorHex, fallback: Self.defaultLightTertiaryTextColorHex)
        self.darkPrimaryTextColorHex = Self.normalizedTextColorHex(darkPrimaryTextColorHex, fallback: Self.defaultDarkPrimaryTextColorHex)
        self.darkSecondaryTextColorHex = Self.normalizedTextColorHex(darkSecondaryTextColorHex, fallback: Self.defaultDarkSecondaryTextColorHex)
        self.darkTertiaryTextColorHex = Self.normalizedTextColorHex(darkTertiaryTextColorHex, fallback: Self.defaultDarkTertiaryTextColorHex)
        self.fontFamily = fontFamily
        self.tabIcons = tabIcons; self.selectedTabIcons = selectedTabIcons
        self.darkTabIcons = darkTabIcons; self.darkSelectedTabIcons = darkSelectedTabIcons
        self.hideTabText = hideTabText
        self.tabIconSize = tabIconSize
        self.useClassicTabBar = useClassicTabBar
        self.bookshelfHeaderStyle = bookshelfHeaderStyle
        self.bookshelfGridColumnCount = BookshelfGridColumnSetting.sanitize(bookshelfGridColumnCount)
        self.bookshelfListCardHeight = BookshelfListCardSizing.clampedHeight(bookshelfListCardHeight)
        self.bookshelfShowsTags = bookshelfShowsTags
        self.bookshelfTagTextColorMode = bookshelfTagTextColorMode
        self.bookshelfTagCustomTextColorHex = Self.normalizedTextColorHex(
            bookshelfTagCustomTextColorHex,
            fallback: Self.defaultBookshelfTagCustomTextColorHex
        )
        self.readerBottomToolbarStyle = readerBottomToolbarStyle
        self.disableGlassEffect = disableGlassEffect; self.enableFrostedGlass = enableFrostedGlass
        self.frostedGlassOpacity = frostedGlassOpacity; self.transparentModeOpacity = transparentModeOpacity
        self.readerToolbarCardsFollowAppearance = readerToolbarCardsFollowAppearance
        self.progressBarsFollowAppearance = progressBarsFollowAppearance
        self.cardBackground = cardBackground
        self.coverCornerRadius = Self.clampedCoverCornerRadius(coverCornerRadius)
        self.glowIntensity = glowIntensity
        self.defaultBackground = defaultBackground; self.tabBackgrounds = tabBackgrounds
        self.forceDefaultCover = forceDefaultCover
        self.appIconName = appIconName
    }
    
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        isBuiltIn = try c.decode(Bool.self, forKey: .isBuiltIn)
        accentColorHex = try c.decode(String.self, forKey: .accentColorHex)
        darkAccentColorHex = try c.decodeIfPresent(String.self, forKey: .darkAccentColorHex)
        primaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .primaryTextColorHex),
            fallback: Self.defaultLightPrimaryTextColorHex
        )
        secondaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .secondaryTextColorHex),
            fallback: Self.defaultLightSecondaryTextColorHex
        )
        tertiaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .tertiaryTextColorHex),
            fallback: Self.defaultLightTertiaryTextColorHex
        )
        darkPrimaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .darkPrimaryTextColorHex),
            fallback: Self.defaultDarkPrimaryTextColorHex
        )
        darkSecondaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .darkSecondaryTextColorHex),
            fallback: Self.defaultDarkSecondaryTextColorHex
        )
        darkTertiaryTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .darkTertiaryTextColorHex),
            fallback: Self.defaultDarkTertiaryTextColorHex
        )
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
        tabIcons = try c.decode(TabIconSet.self, forKey: .tabIcons)
        selectedTabIcons = try c.decodeIfPresent(TabIconSet.self, forKey: .selectedTabIcons)
        darkTabIcons = try c.decodeIfPresent(TabIconSet.self, forKey: .darkTabIcons)
        darkSelectedTabIcons = try c.decodeIfPresent(TabIconSet.self, forKey: .darkSelectedTabIcons)
        hideTabText = try c.decodeIfPresent(Bool.self, forKey: .hideTabText)
        tabIconSize = try c.decodeIfPresent(CGFloat.self, forKey: .tabIconSize)
        useClassicTabBar = try c.decodeIfPresent(Bool.self, forKey: .useClassicTabBar) ?? false
        bookshelfHeaderStyle = try c.decodeIfPresent(BookshelfHeaderStyle.self, forKey: .bookshelfHeaderStyle) ?? .groupSearch
        bookshelfGridColumnCount = BookshelfGridColumnSetting.sanitize(
            try c.decodeIfPresent(Int.self, forKey: .bookshelfGridColumnCount) ?? BookshelfGridColumnSetting.defaultValue
        )
        bookshelfListCardHeight = BookshelfListCardSizing.clampedHeight(
            try c.decodeIfPresent(CGFloat.self, forKey: .bookshelfListCardHeight) ?? BookshelfListCardSizing.defaultHeight
        )
        bookshelfShowsTags = try c.decodeIfPresent(Bool.self, forKey: .bookshelfShowsTags) ?? true
        bookshelfTagTextColorMode = try c.decodeIfPresent(
            BookshelfTagTextColorMode.self,
            forKey: .bookshelfTagTextColorMode
        ) ?? .colorful
        bookshelfTagCustomTextColorHex = Self.normalizedTextColorHex(
            try c.decodeIfPresent(String.self, forKey: .bookshelfTagCustomTextColorHex),
            fallback: Self.defaultBookshelfTagCustomTextColorHex
        )
        readerToolbarIcons = try c.decodeIfPresent(ReaderToolbarIconSet.self, forKey: .readerToolbarIcons)
        darkReaderToolbarIcons = try c.decodeIfPresent(ReaderToolbarIconSet.self, forKey: .darkReaderToolbarIcons)
        readerToolbarIconSize = try c.decodeIfPresent(CGFloat.self, forKey: .readerToolbarIconSize)
        readerBottomToolbarStyle = try c.decodeIfPresent(ReaderBottomToolbarStyle.self, forKey: .readerBottomToolbarStyle)
        disableGlassEffect = try c.decode(Bool.self, forKey: .disableGlassEffect)
        enableFrostedGlass = try c.decodeIfPresent(Bool.self, forKey: .enableFrostedGlass) ?? false
        frostedGlassOpacity = try c.decodeIfPresent(Double.self, forKey: .frostedGlassOpacity) ?? 0.6
        transparentModeOpacity = try c.decodeIfPresent(Double.self, forKey: .transparentModeOpacity) ?? 0
        readerToolbarCardsFollowAppearance = try c.decodeIfPresent(Bool.self, forKey: .readerToolbarCardsFollowAppearance) ?? false
        progressBarsFollowAppearance = try c.decodeIfPresent(Bool.self, forKey: .progressBarsFollowAppearance) ?? false
        cardBackground = try c.decodeIfPresent(AppThemeCardBackground.self, forKey: .cardBackground) ?? .default
        coverCornerRadius = Self.clampedCoverCornerRadius(
            try c.decodeIfPresent(CGFloat.self, forKey: .coverCornerRadius) ?? Self.defaultCoverCornerRadius
        )
        glowIntensity = try c.decode(Double.self, forKey: .glowIntensity)
        defaultBackground = try c.decode(TabBackground.self, forKey: .defaultBackground)
        tabBackgrounds = try c.decode([String: TabBackground].self, forKey: .tabBackgrounds)
            .filter { TabPage(rawValue: $0.key) != nil }
        
        // 新格式：文件路径
        coverImageFiles = try c.decodeIfPresent([String].self, forKey: .coverImageFiles) ?? []
        darkCoverImageFiles = try c.decodeIfPresent([String].self, forKey: .darkCoverImageFiles) ?? []
        fontFiles = try c.decodeIfPresent([String].self, forKey: .fontFiles) ?? []
        
        // 迁移：从旧 base64 格式读取封面数据到运行时属性
        if coverImageFiles.isEmpty {
            if let base64Array = try? c.decodeIfPresent([String].self, forKey: .defaultCoverImages), !base64Array.isEmpty {
                coverImageDatas = base64Array.compactMap { Data(base64Encoded: $0) }
            } else if let single = try? c.decodeIfPresent(String.self, forKey: .defaultCoverImageBase64) {
                if let data = Data(base64Encoded: single) { coverImageDatas = [data] }
            }
        }
        if darkCoverImageFiles.isEmpty {
            if let base64Array = try? c.decodeIfPresent([String].self, forKey: .darkDefaultCoverImages), !base64Array.isEmpty {
                darkCoverImageDatas = base64Array.compactMap { Data(base64Encoded: $0) }
            }
        }
        
        forceDefaultCover = try c.decodeIfPresent(Bool.self, forKey: .forceDefaultCover) ?? false
        appIconName = try c.decodeIfPresent(String.self, forKey: .appIconName)

        splashEnabled = try c.decodeIfPresent(Bool.self, forKey: .splashEnabled) ?? false
        splashDuration = try c.decodeIfPresent(Double.self, forKey: .splashDuration) ?? 2.0
        splashRotation = try c.decodeIfPresent(SplashRotation.self, forKey: .splashRotation) ?? .random
        splashImageFiles = try c.decodeIfPresent([String].self, forKey: .splashImageFiles) ?? []
        darkSplashImageFiles = try c.decodeIfPresent([String].self, forKey: .darkSplashImageFiles) ?? []
        // splashImageDatas / darkSplashImageDatas 不解码，由 ThemeFileManager 水合
    }
    
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(isBuiltIn, forKey: .isBuiltIn)
        try c.encode(accentColorHex, forKey: .accentColorHex)
        try c.encodeIfPresent(darkAccentColorHex, forKey: .darkAccentColorHex)
        try c.encode(primaryTextColorHex, forKey: .primaryTextColorHex)
        try c.encode(secondaryTextColorHex, forKey: .secondaryTextColorHex)
        try c.encode(tertiaryTextColorHex, forKey: .tertiaryTextColorHex)
        try c.encode(darkPrimaryTextColorHex, forKey: .darkPrimaryTextColorHex)
        try c.encode(darkSecondaryTextColorHex, forKey: .darkSecondaryTextColorHex)
        try c.encode(darkTertiaryTextColorHex, forKey: .darkTertiaryTextColorHex)
        try c.encodeIfPresent(fontFamily, forKey: .fontFamily)
        try c.encode(tabIcons, forKey: .tabIcons)
        try c.encodeIfPresent(selectedTabIcons, forKey: .selectedTabIcons)
        try c.encodeIfPresent(darkTabIcons, forKey: .darkTabIcons)
        try c.encodeIfPresent(darkSelectedTabIcons, forKey: .darkSelectedTabIcons)
        try c.encodeIfPresent(hideTabText, forKey: .hideTabText)
        try c.encodeIfPresent(tabIconSize, forKey: .tabIconSize)
        if useClassicTabBar { try c.encode(useClassicTabBar, forKey: .useClassicTabBar) }
        try c.encode(bookshelfHeaderStyle, forKey: .bookshelfHeaderStyle)
        try c.encode(BookshelfGridColumnSetting.sanitize(bookshelfGridColumnCount), forKey: .bookshelfGridColumnCount)
        try c.encode(BookshelfListCardSizing.clampedHeight(bookshelfListCardHeight), forKey: .bookshelfListCardHeight)
        try c.encode(bookshelfShowsTags, forKey: .bookshelfShowsTags)
        try c.encode(bookshelfTagTextColorMode, forKey: .bookshelfTagTextColorMode)
        try c.encode(bookshelfTagCustomTextColorHex, forKey: .bookshelfTagCustomTextColorHex)
        try c.encodeIfPresent(readerToolbarIcons, forKey: .readerToolbarIcons)
        try c.encodeIfPresent(darkReaderToolbarIcons, forKey: .darkReaderToolbarIcons)
        try c.encodeIfPresent(readerToolbarIconSize, forKey: .readerToolbarIconSize)
        try c.encodeIfPresent(readerBottomToolbarStyle, forKey: .readerBottomToolbarStyle)
        try c.encode(disableGlassEffect, forKey: .disableGlassEffect)
        try c.encode(enableFrostedGlass, forKey: .enableFrostedGlass)
        try c.encode(frostedGlassOpacity, forKey: .frostedGlassOpacity)
        try c.encode(transparentModeOpacity, forKey: .transparentModeOpacity)
        try c.encode(readerToolbarCardsFollowAppearance, forKey: .readerToolbarCardsFollowAppearance)
        try c.encode(progressBarsFollowAppearance, forKey: .progressBarsFollowAppearance)
        try c.encode(cardBackground, forKey: .cardBackground)
        try c.encode(coverCornerRadius, forKey: .coverCornerRadius)
        try c.encode(glowIntensity, forKey: .glowIntensity)
        try c.encode(defaultBackground, forKey: .defaultBackground)
        try c.encode(tabBackgrounds, forKey: .tabBackgrounds)
        if !coverImageFiles.isEmpty { try c.encode(coverImageFiles, forKey: .coverImageFiles) }
        if !darkCoverImageFiles.isEmpty { try c.encode(darkCoverImageFiles, forKey: .darkCoverImageFiles) }
        if !fontFiles.isEmpty { try c.encode(fontFiles, forKey: .fontFiles) }
        if forceDefaultCover { try c.encode(forceDefaultCover, forKey: .forceDefaultCover) }
        try c.encodeIfPresent(appIconName, forKey: .appIconName)
        if splashEnabled { try c.encode(splashEnabled, forKey: .splashEnabled) }
        if splashDuration != 2.0 { try c.encode(splashDuration, forKey: .splashDuration) }
        if splashRotation != .random { try c.encode(splashRotation, forKey: .splashRotation) }
        if !splashImageFiles.isEmpty { try c.encode(splashImageFiles, forKey: .splashImageFiles) }
        if !darkSplashImageFiles.isEmpty { try c.encode(darkSplashImageFiles, forKey: .darkSplashImageFiles) }
        // coverImageDatas / darkCoverImageDatas / splashImageDatas / darkSplashImageDatas 不编码，由 ThemeFileManager 写入文件
    }

    static func == (lhs: AppTheme, rhs: AppTheme) -> Bool {
        guard lhs.id == rhs.id else { return false }
        guard lhs.name == rhs.name else { return false }
        guard lhs.isBuiltIn == rhs.isBuiltIn else { return false }
        guard lhs.accentColorHex == rhs.accentColorHex else { return false }
        guard lhs.darkAccentColorHex == rhs.darkAccentColorHex else { return false }
        guard lhs.primaryTextColorHex == rhs.primaryTextColorHex else { return false }
        guard lhs.secondaryTextColorHex == rhs.secondaryTextColorHex else { return false }
        guard lhs.tertiaryTextColorHex == rhs.tertiaryTextColorHex else { return false }
        guard lhs.darkPrimaryTextColorHex == rhs.darkPrimaryTextColorHex else { return false }
        guard lhs.darkSecondaryTextColorHex == rhs.darkSecondaryTextColorHex else { return false }
        guard lhs.darkTertiaryTextColorHex == rhs.darkTertiaryTextColorHex else { return false }
        guard lhs.fontFamily == rhs.fontFamily else { return false }
        guard lhs.tabIcons == rhs.tabIcons else { return false }
        guard lhs.selectedTabIcons == rhs.selectedTabIcons else { return false }
        guard lhs.darkTabIcons == rhs.darkTabIcons else { return false }
        guard lhs.darkSelectedTabIcons == rhs.darkSelectedTabIcons else { return false }
        guard lhs.hideTabText == rhs.hideTabText else { return false }
        guard lhs.tabIconSize == rhs.tabIconSize else { return false }
        guard lhs.useClassicTabBar == rhs.useClassicTabBar else { return false }
        guard lhs.bookshelfHeaderStyle == rhs.bookshelfHeaderStyle else { return false }
        guard lhs.bookshelfGridColumnCount == rhs.bookshelfGridColumnCount else { return false }
        guard lhs.bookshelfListCardHeight == rhs.bookshelfListCardHeight else { return false }
        guard lhs.bookshelfShowsTags == rhs.bookshelfShowsTags else { return false }
        guard lhs.bookshelfTagTextColorMode == rhs.bookshelfTagTextColorMode else { return false }
        guard lhs.bookshelfTagCustomTextColorHex == rhs.bookshelfTagCustomTextColorHex else { return false }
        guard lhs.readerToolbarIcons == rhs.readerToolbarIcons else { return false }
        guard lhs.darkReaderToolbarIcons == rhs.darkReaderToolbarIcons else { return false }
        guard lhs.readerToolbarIconSize == rhs.readerToolbarIconSize else { return false }
        guard lhs.readerBottomToolbarStyle == rhs.readerBottomToolbarStyle else { return false }
        guard lhs.disableGlassEffect == rhs.disableGlassEffect else { return false }
        guard lhs.enableFrostedGlass == rhs.enableFrostedGlass else { return false }
        guard lhs.frostedGlassOpacity == rhs.frostedGlassOpacity else { return false }
        guard lhs.transparentModeOpacity == rhs.transparentModeOpacity else { return false }
        guard lhs.readerToolbarCardsFollowAppearance == rhs.readerToolbarCardsFollowAppearance else { return false }
        guard lhs.progressBarsFollowAppearance == rhs.progressBarsFollowAppearance else { return false }
        guard lhs.cardBackground == rhs.cardBackground else { return false }
        guard lhs.coverCornerRadius == rhs.coverCornerRadius else { return false }
        guard lhs.glowIntensity == rhs.glowIntensity else { return false }
        guard lhs.defaultBackground == rhs.defaultBackground else { return false }
        guard lhs.tabBackgrounds == rhs.tabBackgrounds else { return false }
        guard lhs.coverImageFiles == rhs.coverImageFiles else { return false }
        guard lhs.darkCoverImageFiles == rhs.darkCoverImageFiles else { return false }
        guard lhs.coverImageDatas == rhs.coverImageDatas else { return false }
        guard lhs.darkCoverImageDatas == rhs.darkCoverImageDatas else { return false }
        guard lhs.fontFiles == rhs.fontFiles else { return false }
        guard lhs.forceDefaultCover == rhs.forceDefaultCover else { return false }
        guard lhs.appIconName == rhs.appIconName else { return false }
        guard lhs.splashEnabled == rhs.splashEnabled else { return false }
        guard lhs.splashDuration == rhs.splashDuration else { return false }
        guard lhs.splashRotation == rhs.splashRotation else { return false }
        guard lhs.splashImageFiles == rhs.splashImageFiles else { return false }
        guard lhs.darkSplashImageFiles == rhs.darkSplashImageFiles else { return false }
        guard lhs.splashImageDatas == rhs.splashImageDatas else { return false }
        guard lhs.darkSplashImageDatas == rhs.darkSplashImageDatas else { return false }
        return true
    }

    var clampedCoverCornerRadius: CGFloat {
        Self.clampedCoverCornerRadius(coverCornerRadius)
    }

    static func clampedCoverCornerRadius(_ radius: CGFloat) -> CGFloat {
        guard radius.isFinite else { return defaultCoverCornerRadius }
        return min(max(radius, coverCornerRadiusRange.lowerBound), coverCornerRadiusRange.upperBound)
    }
    
    /// 随机解码一张默认封面图（根据 colorScheme 选择）
    func randomDefaultCoverImage(colorScheme: ColorScheme = .light) -> UIImage? {
        let images = (colorScheme == .dark && !darkCoverImageDatas.isEmpty) ? darkCoverImageDatas : coverImageDatas
        guard let data = images.randomElement() else { return nil }
        return UIImage(data: data)
    }
    
    /// 解码默认封面图（兼容旧接口，返回第一张）
    func decodedDefaultCoverImage() -> UIImage? {
        guard let data = coverImageDatas.first else { return nil }
        return UIImage(data: data)
    }

    /// 随机解码一张启动图（根据 colorScheme 选择，深色未设置时回退亮色）
    func randomSplashImage(colorScheme: ColorScheme = .light) -> UIImage? {
        let images = splashImageDatas(for: colorScheme)
        guard let data = images.randomElement() else { return nil }
        return UIImage(data: data)
    }

    /// 按索引取启动图（顺序轮换用，自动对张数取模；越界或为空返回 nil）
    func splashImage(forIndex index: Int, colorScheme: ColorScheme = .light) -> UIImage? {
        let images = splashImageDatas(for: colorScheme)
        guard !images.isEmpty else { return nil }
        let safeIndex = ((index % images.count) + images.count) % images.count
        return UIImage(data: images[safeIndex])
    }

    /// 当前外观下可用的启动图数据，深色未设置时跟随亮色。
    func splashImageDatas(for colorScheme: ColorScheme) -> [Data] {
        if colorScheme == .dark, !darkSplashImageDatas.isEmpty {
            return darkSplashImageDatas
        }
        return splashImageDatas
    }
    
    /// 获取指定 Tab 的背景配置
    func background(for tab: TabPage) -> TabBackground {
        tabBackgrounds[tab.rawValue] ?? defaultBackground
    }
    
    /// 设置指定 Tab 的背景配置
    mutating func setBackground(_ bg: TabBackground?, for tab: TabPage) {
        if let bg {
            tabBackgrounds[tab.rawValue] = bg
        } else {
            tabBackgrounds.removeValue(forKey: tab.rawValue)
        }
    }
    
    /// 指定 Tab 是否有独立背景
    func hasCustomBackground(for tab: TabPage) -> Bool {
        tabBackgrounds[tab.rawValue] != nil
    }
    
    /// 亮色模式强调色
    var accentColor: Color { Color(hex: accentColorHex) }
    /// 深色模式强调色
    var darkAccentColor: Color { darkAccentColorHex.map { Color(hex: $0) } ?? accentColor }

    func textColor(_ level: AppThemeTextLevel, colorScheme: ColorScheme) -> Color {
        let hex: String = if colorScheme == .dark {
            switch level {
            case .primary: darkPrimaryTextColorHex
            case .secondary: darkSecondaryTextColorHex
            case .tertiary: darkTertiaryTextColorHex
            }
        } else {
            switch level {
            case .primary: primaryTextColorHex
            case .secondary: secondaryTextColorHex
            case .tertiary: tertiaryTextColorHex
            }
        }
        return Color(hex: hex)
    }

    private static func normalizedTextColorHex(_ hex: String?, fallback: String) -> String {
        guard let normalized = normalizedRGBHex(hex) else { return fallback }
        return normalized
    }

    private static func normalizedRGBHex(_ hex: String?) -> String? {
        guard let hex else { return nil }
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutHash = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard !withoutHash.isEmpty,
              withoutHash.rangeOfCharacter(from: CharacterSet(charactersIn: "0123456789ABCDEFabcdef").inverted) == nil else {
            return nil
        }

        switch withoutHash.count {
        case 3:
            return withoutHash.map { "\($0)\($0)" }.joined().uppercased()
        case 6:
            return withoutHash.uppercased()
        default:
            return nil
        }
    }
}

// MARK: - 内置主题

extension AppTheme {
    static let builtInThemes: [AppTheme] = [
        AppTheme(
            id: "ocean", name: "海洋蓝", isBuiltIn: true,
            accentColorHex: "007AFF", darkAccentColorHex: nil,
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 0.84, green: 0.91, blue: 1.0),
                lightSecondary: Color(red: 0.83, green: 0.95, blue: 0.93),
                darkPrimary: Color(red: 0.07, green: 0.20, blue: 0.31),
                darkSecondary: Color(red: 0.06, green: 0.24, blue: 0.22)
            ),
            tabBackgrounds: [:]
        ),
        AppTheme(
            id: "sunset", name: "落日橙", isBuiltIn: true,
            accentColorHex: "FF6B35", darkAccentColorHex: "FF8F5E",
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 1.0, green: 0.90, blue: 0.82),
                lightSecondary: Color(red: 1.0, green: 0.85, blue: 0.88),
                darkPrimary: Color(red: 0.28, green: 0.14, blue: 0.08),
                darkSecondary: Color(red: 0.26, green: 0.10, blue: 0.16)
            ),
            tabBackgrounds: [:]
        ),
        AppTheme(
            id: "forest", name: "森林绿", isBuiltIn: true,
            accentColorHex: "34C759", darkAccentColorHex: nil,
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 0.87, green: 0.96, blue: 0.88),
                lightSecondary: Color(red: 0.90, green: 0.95, blue: 0.85),
                darkPrimary: Color(red: 0.06, green: 0.18, blue: 0.10),
                darkSecondary: Color(red: 0.10, green: 0.20, blue: 0.08)
            ),
            tabBackgrounds: [:]
        ),
        AppTheme(
            id: "lavender", name: "薰衣草", isBuiltIn: true,
            accentColorHex: "AF52DE", darkAccentColorHex: nil,
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 0.91, green: 0.87, blue: 1.0),
                lightSecondary: Color(red: 0.95, green: 0.88, blue: 0.98),
                darkPrimary: Color(red: 0.14, green: 0.10, blue: 0.26),
                darkSecondary: Color(red: 0.20, green: 0.12, blue: 0.24)
            ),
            tabBackgrounds: [:]
        ),
        AppTheme(
            id: "rose", name: "玫瑰粉", isBuiltIn: true,
            accentColorHex: "FF2D55", darkAccentColorHex: nil,
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 1.0, green: 0.88, blue: 0.92),
                lightSecondary: Color(red: 0.98, green: 0.90, blue: 0.95),
                darkPrimary: Color(red: 0.26, green: 0.08, blue: 0.14),
                darkSecondary: Color(red: 0.22, green: 0.10, blue: 0.18)
            ),
            tabBackgrounds: [:]
        ),
        AppTheme(
            id: "amber", name: "琥珀金", isBuiltIn: true,
            accentColorHex: "FF9500", darkAccentColorHex: nil,
            fontFamily: nil, tabIcons: .default, selectedTabIcons: nil, hideTabText: nil,
            disableGlassEffect: false, glowIntensity: 0.6,
            defaultBackground: TabBackground(
                lightPrimary: Color(red: 1.0, green: 0.96, blue: 0.84),
                lightSecondary: Color(red: 0.98, green: 0.93, blue: 0.86),
                darkPrimary: Color(red: 0.22, green: 0.18, blue: 0.06),
                darkSecondary: Color(red: 0.20, green: 0.16, blue: 0.08)
            ),
            tabBackgrounds: [:]
        ),
    ]
}
