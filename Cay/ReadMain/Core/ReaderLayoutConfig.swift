import SwiftUI
import UIKit

enum ReaderTextLayout {
    nonisolated static let bodyLineBreakMode: NSLineBreakMode = .byWordWrapping
    nonisolated static let paragraphIndentCharacter: Character = "　"
    nonisolated static let paragraphIndentString = String(paragraphIndentCharacter)
    nonisolated static let paragraphIndentPlaceholderCharacter: Character = "\u{2060}"
    nonisolated static let paragraphIndentPlaceholder = String(paragraphIndentPlaceholderCharacter)

    /// 正文分页与渲染必须共享同一断行策略，否则会出现分页和实际显示不一致。
    nonisolated static let bodyLineBreakStrategy: NSParagraphStyle.LineBreakStrategy = .standard

    /// 正文排版固定使用简体中文 locale，让句读点保持简体中文的角落字形；
    /// 繁简文字转换仍由 ReaderPaginator.displayText 单独控制。
    nonisolated static func bodyLanguageIdentifier(prefersSimplifiedChinese _: Bool) -> String {
        "zh-Hans"
    }

    nonisolated static func isParagraphIndentScalar(_ scalar: UnicodeScalar) -> Bool {
        scalar == paragraphIndentCharacter.unicodeScalars.first
            || scalar == paragraphIndentPlaceholderCharacter.unicodeScalars.first
    }

    nonisolated private static func paragraphIndentWidth(
        count: Int,
        font: UIFont,
        letterSpacing: CGFloat
    ) -> CGFloat {
        guard count > 0 else { return 0 }
        let indentText = String(repeating: paragraphIndentString, count: count) as NSString
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if letterSpacing != 0 {
            attributes[.kern] = letterSpacing
        }
        return ceil(indentText.size(withAttributes: attributes).width)
    }

    nonisolated static func applyParagraphIndentLayout(
        to attributedText: NSMutableAttributedString,
        textIndent: Int,
        font: UIFont,
        letterSpacing: CGFloat,
        baseParagraphStyle: NSParagraphStyle
    ) {
        guard attributedText.length > 0 else { return }

        let clampedIndent = max(0, min(textIndent, 4))
        let nsText = attributedText.string as NSString
        var paragraphStart = 0

        while paragraphStart < nsText.length {
            let paragraphRange = nsText.paragraphRange(for: NSRange(location: paragraphStart, length: 0))
            let paragraphStyle = (baseParagraphStyle.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()

            var indentCount = 0
            while indentCount < min(clampedIndent, paragraphRange.length) {
                let character = nsText.character(at: paragraphRange.location + indentCount)
                guard let scalar = UnicodeScalar(character),
                      scalar == paragraphIndentCharacter.unicodeScalars.first else {
                    break
                }
                indentCount += 1
            }

            if indentCount > 0 {
                paragraphStyle.firstLineHeadIndent = paragraphIndentWidth(
                    count: indentCount,
                    font: font,
                    letterSpacing: letterSpacing
                )

                let replacement = String(repeating: paragraphIndentPlaceholder, count: indentCount)
                let replacementAttributes = attributedText.attributes(at: paragraphRange.location, effectiveRange: nil)
                attributedText.replaceCharacters(
                    in: NSRange(location: paragraphRange.location, length: indentCount),
                    with: NSAttributedString(string: replacement, attributes: replacementAttributes)
                )
            } else {
                paragraphStyle.firstLineHeadIndent = 0
            }

            attributedText.addAttribute(.paragraphStyle, value: paragraphStyle, range: paragraphRange)
            paragraphStart = NSMaxRange(paragraphRange)
        }
    }
}

enum ReaderLayoutSafeAreaMetrics {
    static let iPadTopInset: CGFloat = 44

    static func topInset(
        rawTop: CGFloat,
        userInterfaceIdiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom
    ) -> CGFloat {
        userInterfaceIdiom == .pad ? iPadTopInset : rawTop
    }
}

/// 与页眉页脚渲染共用页面坐标系，窗口安全区需先转换到该坐标系。
struct ReaderWidgetLayoutMetrics {
    let height: CGFloat
    let safeTop: CGFloat
    let safeBottom: CGFloat

    init(
        pageBounds: CGRect,
        windowSafeAreaFrame: CGRect,
        userInterfaceIdiom: UIUserInterfaceIdiom
    ) {
        height = pageBounds.height
        safeTop = ReaderLayoutSafeAreaMetrics.topInset(
            rawTop: max(0, windowSafeAreaFrame.minY - pageBounds.minY),
            userInterfaceIdiom: userInterfaceIdiom
        )
        safeBottom = max(0, pageBounds.maxY - windowSafeAreaFrame.maxY)
    }

    @MainActor
    init?(view: UIView) {
        guard let window = view.window,
              view.bounds.height > 0,
              window.safeAreaLayoutGuide.layoutFrame.height > 0 else { return nil }
        self.init(
            pageBounds: view.bounds,
            windowSafeAreaFrame: view.convert(window.safeAreaLayoutGuide.layoutFrame, from: window),
            userInterfaceIdiom: view.traitCollection.userInterfaceIdiom
        )
    }
}

// MARK: - 自由布局 Widget

/// Widget 在哪些页面显示
enum WidgetPageScope: String, CaseIterable, Codable {
    case allPages = "所有页"
    case firstPageOnly = "仅首页"
    case normalPageOnly = "仅正文页"
    
    var displayName: String { rawValue }
    
    /// 判断在给定页面条件下是否应该显示
    func shouldShow(isFirstPage: Bool) -> Bool {
        switch self {
        case .allPages: return true
        case .firstPageOnly: return isFirstPage
        case .normalPageOnly: return !isFirstPage
        }
    }
}

/// Widget 文字对齐方式
enum WidgetTextAlignment: String, CaseIterable, Codable {
    case left = "左对齐"
    case center = "居中"
    case right = "右对齐"
    
    var displayName: String { rawValue }
}

/// 自由定位的布局元素，可放置在阅读页面任意位置
struct LayoutWidget: Codable, Identifiable, Equatable {
    let id: UUID
    var item: ReaderDisplayItem
    /// 水平位置百分比 (0.0 = 左边, 1.0 = 右边)
    var xPercent: CGFloat
    /// 垂直位置百分比 (0.0 = 顶部, 1.0 = 底部)
    var yPercent: CGFloat
    /// 字号
    var fontSize: CGFloat
    /// 透明度
    var opacity: CGFloat
    /// 自定义颜色（nil 时使用文字颜色）
    var customColorHex: String?
    /// 自定义文本内容（仅 .customText 类型使用）
    var customText: String?
    /// 自定义日期格式（仅 .customDateFormat 类型使用）
    var customDateFormat: String?
    /// 显示范围（所有页 / 仅首页 / 仅正文页）
    var pageScope: WidgetPageScope
    /// 文字对齐方式
    var textAlignment: WidgetTextAlignment
    
    init(
        id: UUID = UUID(),
        item: ReaderDisplayItem,
        xPercent: CGFloat = 0.5,
        yPercent: CGFloat = 0.05,
        fontSize: CGFloat = 12,
        opacity: CGFloat = 0.4,
        customColorHex: String? = nil,
        customText: String? = nil,
        customDateFormat: String? = nil,
        pageScope: WidgetPageScope = .allPages,
        textAlignment: WidgetTextAlignment = .left
    ) {
        self.id = id
        self.item = item
        self.xPercent = xPercent
        self.yPercent = yPercent
        self.fontSize = fontSize
        self.opacity = opacity
        self.customColorHex = customColorHex
        self.customText = customText
        self.customDateFormat = customDateFormat
        self.pageScope = pageScope
        self.textAlignment = textAlignment
    }
    
    // 向后兼容：旧版本没有 textAlignment 字段
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        item = try container.decode(ReaderDisplayItem.self, forKey: .item)
        xPercent = try container.decode(CGFloat.self, forKey: .xPercent)
        yPercent = try container.decode(CGFloat.self, forKey: .yPercent)
        fontSize = try container.decode(CGFloat.self, forKey: .fontSize)
        opacity = try container.decode(CGFloat.self, forKey: .opacity)
        customColorHex = try container.decodeIfPresent(String.self, forKey: .customColorHex)
        customText = try container.decodeIfPresent(String.self, forKey: .customText)
        customDateFormat = try container.decodeIfPresent(String.self, forKey: .customDateFormat)
        pageScope = try container.decode(WidgetPageScope.self, forKey: .pageScope)
        textAlignment = try container.decodeIfPresent(WidgetTextAlignment.self, forKey: .textAlignment) ?? .left
    }
    
    /// 默认布局 widgets（模拟经典页眉页脚布局）
    /// 位置基于屏幕百分比，适配不同机型：
    /// - 顶部组件在安全区内侧（灵动岛/刘海下方），留 8pt 间距
    /// - 底部组件在安全区内侧（底部 R 角上方），留 8pt 间距
    static func defaultWidgets(screenHeight: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) -> [LayoutWidget] {
        // 顶部 widget：紧贴安全区内侧（灵动岛/刘海下方），距安全区 2pt
        let topY = (safeTop + 2) / screenHeight
        // 底部 widget：安全区内侧（R 角上方），距安全区底部 8pt
        // 确保 widget 不会伸入底部圆角区域
        let bottomY = (screenHeight - safeBottom - 8) / screenHeight
        
        return [
            // 首页
            LayoutWidget(item: .bookName, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .left),
            LayoutWidget(item: .currentTime, xPercent: 0.92, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .right),
            LayoutWidget(item: .batteryIcon, xPercent: 0.06, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .left),
            LayoutWidget(item: .totalProgress, xPercent: 0.94, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .right),
            // 正文页
            LayoutWidget(item: .chapterTitle, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .left),
            LayoutWidget(item: .currentTime, xPercent: 0.92, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .right),
            LayoutWidget(item: .batteryIcon, xPercent: 0.06, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .left),
            LayoutWidget(item: .pageProgress, xPercent: 0.5, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .center),
            LayoutWidget(item: .totalProgress, xPercent: 0.94, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .right),
        ]
    }
}

// MARK: - 页眉页脚显示内容类型

/// 可显示在页眉/页脚的内容项
enum ReaderDisplayItem: String, CaseIterable, Codable {
    case none = "无"
    case bookName = "书名"
    case chapterTitle = "章节名"
    case chapterTitleShort = "章节名(简短)"  // 截断过长的章节名
    case pageProgress = "本章进度"     // 1/10
    case pageProgressText = "本章进度(文字)"  // 第1页/共10页
    case totalProgress = "总进度"      // 50%
    case totalProgressBar = "进度条"   // 图形化进度
    case currentTime = "当前时间"
    case currentTimeWithSeconds = "时间(含秒)"
    case currentDate = "当前日期"
    case customDateFormat = "自定义日期格式"  // 用户自定义 DateFormatter 格式串
    case batteryLevel = "电量"
    case batteryIcon = "电量图标"
    case batteryIconWithNumber = "电量图标(数字)"
    case batteryBar = "电量条"         // 图形化电池指示器
    case chapterCount = "章节数"       // 第10章/共100章
    case chapterCountShort = "章节(简短)"  // 10/100
    case weekday = "星期"
    case readingDuration = "阅读时长"   // 已读 32 分钟
    case remainingTime = "剩余时间"     // 基于翻页速度估算
    case customText = "自定义文本"       // 用户输入任意字符串
    
    var displayName: String {
        return self.rawValue
    }
    
    /// 是否为动态内容（需要定时刷新）
    var isDynamic: Bool {
        switch self {
        case .currentTime, .currentTimeWithSeconds, .currentDate, .customDateFormat,
             .batteryLevel, .batteryIcon, .batteryIconWithNumber, .batteryBar, .weekday,
             .readingDuration, .remainingTime:
            return true
        default:
            return false
        }
    }
    
    /// 是否为特殊渲染项（需要自定义视图而非文本）
    var isGraphical: Bool {
        switch self {
        case .batteryIcon, .batteryIconWithNumber, .batteryBar, .totalProgressBar:
            return true
        default:
            return false
        }
    }

    func symbolName(context: ReaderDisplayContext) -> String? {
        switch self {
        case .batteryIcon:
            let level = context.batteryFraction
            if level < 0 { return "battery.100" } // 模拟器或未知状态
            if level <= 0.12 { return "battery.0" }
            if level <= 0.37 { return "battery.25" }
            if level <= 0.62 { return "battery.50" }
            if level <= 0.87 { return "battery.75" }
            return "battery.100"
        case .batteryIconWithNumber:
            let level = context.batteryFraction
            if level < 0 { return "custom.battery.number.100" } // 模拟器或未知状态
            let percent = Int(max(0, min(100, level * 100)))
            return "custom.battery.number.\(percent)"
        default:
            return nil
        }
    }

    func symbolVariableValue(context: ReaderDisplayContext) -> Double? {
        switch self {
        default:
            return nil
        }
    }
    
    // MARK: - DateFormatter 静态缓存（避免每次 getContent 重新创建）
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private static let timeWithSecondsFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "MM-dd"; return f
    }()
    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "EEEE"; return f
    }()
    
    /// 获取显示内容
    func getContent(context: ReaderDisplayContext) -> String {
        switch self {
        case .none:
            return ""
        case .bookName:
            return context.bookName
        case .chapterTitle:
            return context.chapterTitle
        case .chapterTitleShort:
            let title = context.chapterTitle
            let maxLen = context.chapterTitleShortMaxLength
            return title.count > maxLen ? String(title.prefix(maxLen)) + "..." : title
        case .pageProgress:
            return "\(context.currentPageInChapter + 1)/\(context.totalPagesInChapter)"
        case .pageProgressText:
            return "第\(context.currentPageInChapter + 1)页/共\(context.totalPagesInChapter)页"
        case .totalProgress:
            let percent = context.totalChapters > 0 
                ? Double(context.currentChapterIndex + 1) / Double(context.totalChapters) * 100 
                : 0
            return String(format: "%.1f%%", percent)
        case .totalProgressBar:
            // 返回进度百分比数值供图形化渲染，文本回退时使用 ●○
            let percent = context.totalChapters > 0 
                ? Double(context.currentChapterIndex + 1) / Double(context.totalChapters) 
                : 0
            let filled = Int(percent * 10)
            return String(repeating: "●", count: filled) + String(repeating: "○", count: 10 - filled)
        case .currentTime:
            return Self.timeFormatter.string(from: Date())
        case .currentTimeWithSeconds:
            return Self.timeWithSecondsFormatter.string(from: Date())
        case .currentDate:
            return Self.dateFormatter.string(from: Date())
        case .customDateFormat:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = context.customDateFormatString
            return formatter.string(from: Date())
        case .batteryLevel:
            if !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
            }
            let level = Int(UIDevice.current.batteryLevel * 100)
            return level >= 0 ? "\(level)%" : "--"
        case .batteryIcon, .batteryIconWithNumber:
            return ""
        case .batteryBar:
            // 返回电量百分比供图形化渲染
            if !UIDevice.current.isBatteryMonitoringEnabled {
                UIDevice.current.isBatteryMonitoringEnabled = true
            }
            let level = UIDevice.current.batteryLevel
            return level >= 0 ? "\(Int(level * 100))" : "-1"
        case .chapterCount:
            return "第\(context.currentChapterIndex + 1)章/共\(context.totalChapters)章"
        case .chapterCountShort:
            return "\(context.currentChapterIndex + 1)/\(context.totalChapters)"
        case .weekday:
            return Self.weekdayFormatter.string(from: Date())
        case .readingDuration:
            let minutes = context.readingDurationMinutes
            if minutes < 1 { return "刚刚开始" }
            if minutes < 60 { return "已读 \(minutes) 分钟" }
            return "已读 \(minutes / 60) 小时 \(minutes % 60) 分钟"
        case .remainingTime:
            if let remaining = context.estimatedRemainingMinutes {
                if remaining < 1 { return "即将读完" }
                if remaining < 60 { return "约 \(remaining) 分钟" }
                return "约 \(remaining / 60) 小时 \(remaining % 60) 分钟"
            }
            return "--"
        case .customText:
            return context.customDisplayText
        }
    }
}

/// 显示内容的上下文信息
struct ReaderDisplayContext {
    let bookName: String
    let chapterTitle: String
    let currentChapterIndex: Int
    let totalChapters: Int
    let currentPageInChapter: Int
    let totalPagesInChapter: Int
    let isFirstPageOfChapter: Bool
    
    // 扩展字段
    var readingDurationMinutes: Int = 0              // 阅读时长（分钟）
    var estimatedRemainingMinutes: Int? = nil         // 预估剩余时间（分钟）
    var customDisplayText: String = ""                // 自定义文本
    var customDateFormatString: String = "yyyy/MM/dd HH:mm"  // 自定义日期格式
    var chapterTitleShortMaxLength: Int = 10          // 章节名简短截断长度

    /// 总进度（0.0~1.0）
    var totalProgressFraction: Double {
        totalChapters > 0 ? Double(currentChapterIndex + 1) / Double(totalChapters) : 0
    }
    
    /// 电池电量（0.0~1.0），负数表示未知
    var batteryFraction: Double {
        if !UIDevice.current.isBatteryMonitoringEnabled {
            UIDevice.current.isBatteryMonitoringEnabled = true
        }
        return Double(UIDevice.current.batteryLevel)
    }
}

// MARK: - 内容区域配置

/// 首页章节标题配置
struct ChapterTitleConfig: Codable, Equatable {
    var isEnabled: Bool = true
    var fontSize: CGFloat = 22
    var fontWeight: String = "semibold"  // regular, medium, semibold, bold
    var alignment: String = "left"       // left, center, right
    var topSpacing: CGFloat = 16         // 与页眉的间距
    var bottomSpacing: CGFloat = 24      // 与正文的间距
    var showFullTitle: Bool = true       // 显示完整标题，否则截断
    var maxLines: Int = 2                // 最大行数
    
    /// 是否启用高级 CSS 样式（默认关闭，使用原生标题）
    var useHTMLMode: Bool = false
    /// HTML/CSS 模板内容，占位符："章节名" → 实际标题，"章节数" → 章节序号
    var htmlTemplate: String = ""
    /// CSS 模式下是否跟随阅读字体
    var useCustomFont: Bool = false
    /// CSS 模式下章节标题区域高度（用户手动调节）
    var htmlHeight: CGFloat = 120
    /// CSS 模式下是否显示章节名（关闭后只显示章节数）
    var showChapterName: Bool = true
    /// 从完整章节标题中提取“章节数”的正则。若包含捕获组，优先使用第一个捕获组。
    var chapterNumberRegex: String = ChapterTitleConfig.defaultChapterNumberRegex

    /// 章节数字体（空 = 跟随阅读字体）
    var chapterNumberFont: String = ""
    /// 章节名字体（空 = 跟随阅读字体）
    var chapterNameFont: String = ""
    /// 可视化设计器项目 JSON，仅用于再次打开设计器恢复状态；阅读渲染仍只信任 htmlTemplate。
    var designerProjectJSON: String = ""
    /// htmlTemplate / designerProjectJSON 当前引用的本地图片资源 ID。
    var assetIds: [String] = []
    static let renderCacheVersion = "chapter-title-dom-height-v3"
    /// 默认 CSS 模板（简约居中）
    static let defaultHTMLTemplate: String = """
    <div style="text-align:center; padding:20px 0;">
        <p style="color:#888; font-size:0.85em; margin:0 0 6px 0; font-family:章节数字体;">章节数</p>
        <h2 style="color:#333; font-size:1.4em; font-weight:600; margin:0; font-family:章节名字体;">章节名</h2>
    </div>
    """

    /// 默认章节数提取规则：匹配”第一章 / 第12回 / 第三话”这类前缀。
    static let defaultChapterNumberRegex: String = #"第\s*[0-9０-９零一二三四五六七八九十百千万两〇○壹贰叁肆伍陆柒捌玖拾佰仟]+\s*[章节回卷篇话节集]"#
    
    /// 是否使用 CSS 模板渲染
    var isHTMLMode: Bool { useHTMLMode && !htmlTemplate.isEmpty }
    
    var uiFontWeight: UIFont.Weight {
        switch fontWeight {
        case "regular": return .regular
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        default: return .semibold
        }
    }
    
    var textAlignment: NSTextAlignment {
        switch alignment {
        case "left": return .left
        case "center": return .center
        case "right": return .right
        default: return .left
        }
    }

    func resolvedUIFont(fontFamily: String) -> UIFont {
        if fontFamily != "System", let customFont = UIFont(name: fontFamily, size: fontSize) {
            var traits: UIFontDescriptor.SymbolicTraits = []
            switch fontWeight {
            case "bold":
                traits.insert(.traitBold)
            case "semibold", "medium":
                break
            default:
                break
            }
            if !traits.isEmpty,
               let descriptor = customFont.fontDescriptor.withSymbolicTraits(traits) {
                return UIFont(descriptor: descriptor, size: fontSize)
            }
            return customFont
        }
        return UIFont.systemFont(ofSize: fontSize, weight: uiFontWeight)
    }
    
    // 向后兼容：旧版本可能缺少新字段
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        fontSize = try container.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 22
        fontWeight = try container.decodeIfPresent(String.self, forKey: .fontWeight) ?? "semibold"
        alignment = try container.decodeIfPresent(String.self, forKey: .alignment) ?? "left"
        topSpacing = try container.decodeIfPresent(CGFloat.self, forKey: .topSpacing) ?? 16
        bottomSpacing = try container.decodeIfPresent(CGFloat.self, forKey: .bottomSpacing) ?? 24
        showFullTitle = try container.decodeIfPresent(Bool.self, forKey: .showFullTitle) ?? true
        maxLines = try container.decodeIfPresent(Int.self, forKey: .maxLines) ?? 2
        useHTMLMode = try container.decodeIfPresent(Bool.self, forKey: .useHTMLMode) ?? false
        let decodedTemplate = try container.decodeIfPresent(String.self, forKey: .htmlTemplate) ?? ""
        htmlTemplate = decodedTemplate
        useCustomFont = try container.decodeIfPresent(Bool.self, forKey: .useCustomFont) ?? false
        htmlHeight = try container.decodeIfPresent(CGFloat.self, forKey: .htmlHeight) ?? 120
        showChapterName = try container.decodeIfPresent(Bool.self, forKey: .showChapterName) ?? true
        let decodedRegex = try container.decodeIfPresent(String.self, forKey: .chapterNumberRegex) ?? ""
        chapterNumberRegex = decodedRegex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ChapterTitleConfig.defaultChapterNumberRegex : decodedRegex
        chapterNumberFont = try container.decodeIfPresent(String.self, forKey: .chapterNumberFont) ?? ""
        chapterNameFont = try container.decodeIfPresent(String.self, forKey: .chapterNameFont) ?? ""
        designerProjectJSON = try container.decodeIfPresent(String.self, forKey: .designerProjectJSON) ?? ""
        let decodedAssetIds = try container.decodeIfPresent([String].self, forKey: .assetIds) ?? []
        assetIds = Array(Set(decodedAssetIds + ChapterTitleAssetManager.extractAssetIDs(from: [htmlTemplate, designerProjectJSON]))).sorted()
    }

    /// 包含所有影响渲染结果的属性的综合 hash（用于缓存键）
    /// 使用确定性 FNV-1a 算法，确保跨进程重启后磁盘缓存仍然有效
    /// - Parameter fontFamily: 当前阅读字体（影响 CSS 渲染结果，必须纳入缓存键）
    func renderHash(fontFamily: String = "System") -> Int {
        let combined = "\(Self.renderCacheVersion)\0\(htmlTemplate)\0\(chapterNumberFont)\0\(chapterNameFont)\0\(useCustomFont)\0\(showChapterName)\0\(chapterNumberRegex)\0\(fontFamily)"
        var hash: UInt64 = 14695981039346656037 // FNV-1a offset basis
        for byte in combined.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211 // FNV-1a prime
        }
        return Int(bitPattern: UInt(hash))
    }
    
    init(
        isEnabled: Bool = true,
        fontSize: CGFloat = 22,
        fontWeight: String = "semibold",
        alignment: String = "left",
        topSpacing: CGFloat = 16,
        bottomSpacing: CGFloat = 24,
        showFullTitle: Bool = true,
        maxLines: Int = 2,
        useHTMLMode: Bool = false,
        htmlTemplate: String = "",
        useCustomFont: Bool = false,
        htmlHeight: CGFloat = 120,
        showChapterName: Bool = true,
        chapterNumberRegex: String = ChapterTitleConfig.defaultChapterNumberRegex,
        chapterNumberFont: String = "",
        chapterNameFont: String = "",
        designerProjectJSON: String = "",
        assetIds: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.alignment = alignment
        self.topSpacing = topSpacing
        self.bottomSpacing = bottomSpacing
        self.showFullTitle = showFullTitle
        self.maxLines = maxLines
        self.useHTMLMode = useHTMLMode
        self.htmlTemplate = htmlTemplate
        self.useCustomFont = useCustomFont
        self.htmlHeight = htmlHeight
        self.showChapterName = showChapterName
        self.chapterNumberRegex = chapterNumberRegex
        self.chapterNumberFont = chapterNumberFont
        self.chapterNameFont = chapterNameFont
        self.designerProjectJSON = designerProjectJSON
        self.assetIds = Array(Set(assetIds + ChapterTitleAssetManager.extractAssetIDs(from: [htmlTemplate, designerProjectJSON]))).sorted()
    }
    
    static let `default` = ChapterTitleConfig()
}

// MARK: - CSS 章节标题高度缓存

/// 缓存 WKWebView 实际测量的章节标题内容高度，避免重复测量和闪烁。
/// 内存缓存 + UserDefaults 磁盘持久化，重启 app 后无需重新测量。
/// key = "template_hash_chapterTitle_width"
class ChapterTitleHeightCache {
    static let shared = ChapterTitleHeightCache()
    private var cache: [String: CGFloat] = [:]
    /// 每个模板+宽度组合的背景参考高度（所有标题中的最小实测高度）
    /// 用于固定 background-size，防止长标题换行导致背景图变大
    private var bgRefCache: [String: CGFloat] = [:]
    private let diskKey = "ChapterTitleHeightCache_v7"
    private let bgRefDiskKey = "ChapterTitleBgRefHeightCache_v1"
    private let maxDiskEntries = 500
    private var persistWorkItem: DispatchWorkItem?
    
    private init() {
        // 从 UserDefaults 恢复持久化缓存
        if let dict = UserDefaults.standard.dictionary(forKey: diskKey) as? [String: Double] {
            for (k, v) in dict { cache[k] = CGFloat(v) }
        }
        if let dict = UserDefaults.standard.dictionary(forKey: bgRefDiskKey) as? [String: Double] {
            for (k, v) in dict { bgRefCache[k] = CGFloat(v) }
        }
    }
    
    func measuredHeight(for key: String) -> CGFloat? { cache[key] }
    
    func setMeasuredHeight(_ height: CGFloat, for key: String) {
        let old = cache[key]
        cache[key] = height
        // 实测高度变化后，分页和显示必须重新计算布局。
        if old == nil || abs(height - (old ?? 0)) > 0.5 {
            ReaderLayoutCalculator.invalidateLayoutCache()
            schedulePersist()
        }
    }
    
    func clear() {
        cache.removeAll()
        bgRefCache.removeAll()
        ReaderLayoutCalculator.invalidateLayoutCache()
        persistWorkItem?.cancel()
        UserDefaults.standard.removeObject(forKey: diskKey)
        UserDefaults.standard.removeObject(forKey: bgRefDiskKey)
    }
    
    static func cacheKey(templateHash: Int, title: String, width: CGFloat) -> String {
        "\(templateHash)_\(title)_\(Int(width))"
    }
    
    /// 背景参考高度的 key：只取决于模板和宽度（不含标题内容）
    static func bgRefKey(templateHash: Int, width: CGFloat) -> String {
        "bgRef_\(templateHash)_\(Int(width))"
    }
    
    /// 获取模板的背景参考高度（所有标题中的最小实测高度）
    func bgRefHeight(for key: String) -> CGFloat? { bgRefCache[key] }
    
    /// 更新背景参考高度：取已有值与新值的最小值
    func updateBgRefHeight(_ height: CGFloat, for key: String) {
        let old = bgRefCache[key]
        let newVal = old.map { min($0, height) } ?? height
        if old == nil || abs(newVal - (old ?? 0)) > 0.5 {
            bgRefCache[key] = newVal
            schedulePersist()
        }
    }
    
    // MARK: - 磁盘持久化（防抖）
    
    private func schedulePersist() {
        persistWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.persistToDisk()
        }
        persistWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }
    
    private func persistToDisk() {
        var dict: [String: Double] = [:]
        let entries = cache.count > maxDiskEntries
            ? Dictionary(uniqueKeysWithValues: Array(cache.suffix(maxDiskEntries)))
            : cache
        for (k, v) in entries { dict[k] = Double(v) }
        UserDefaults.standard.set(dict, forKey: diskKey)
        
        // 持久化背景参考高度缓存
        var bgDict: [String: Double] = [:]
        for (k, v) in bgRefCache { bgDict[k] = Double(v) }
        UserDefaults.standard.set(bgDict, forKey: bgRefDiskKey)
    }
}

// MARK: - 布局计算器

/// 阅读布局计算器 - 负责根据配置计算各区域的尺寸和位置
class ReaderLayoutCalculator {

    /// 离屏标题渲染也会注册窗口，阅读布局只能使用前台场景的主窗口。
    static var readerWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter {
                $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
            }
            .compactMap { $0.keyWindow }
            .first
    }
    
    /// 尺寸和安全区作为同一份快照，确保分页和渲染使用一致的值。
    struct WindowMetrics: Equatable {
        let bounds: CGRect
        let safeArea: SafeAreaInsets
    }

    struct WindowMetricsCache {
        private var cached: WindowMetrics?
        private var lastKnown: WindowMetrics?

        mutating func resolve(current: () -> WindowMetrics?) throws -> WindowMetrics {
            if let cached { return cached }
            if let metrics = current(),
               metrics.bounds.width.isFinite, metrics.bounds.height.isFinite,
               metrics.bounds.width > 0, metrics.bounds.height > 0 {
                cached = metrics
                lastKnown = metrics
                return metrics
            }
            // 后台/前台切换期间可能没有前台 keyWindow。沿用最后一次有效布局，
            // 窗口恢复后应立即重新采样；首次布局缺少真实尺寸时交给调用方等待。
            guard let lastKnown else { throw ReaderPaginationError.windowUnavailable }
            return lastKnown
        }

        mutating func invalidate() {
            cached = nil
        }
    }

    private static var windowMetricsCache = WindowMetricsCache()

    private static func currentWindowMetrics() throws -> WindowMetrics {
        try windowMetricsCache.resolve {
            guard let window = readerWindow else { return nil }
            return WindowMetrics(
                bounds: window.bounds,
                safeArea: SafeAreaInsets(
                    top: ReaderLayoutSafeAreaMetrics.topInset(rawTop: window.safeAreaInsets.top),
                    bottom: max(window.safeAreaInsets.bottom, 12),
                    left: 0,
                    right: 0
                )
            )
        }
    }
    
    /// 安全区域配置
    struct SafeAreaInsets: Equatable {
        let top: CGFloat
        let bottom: CGFloat
        let left: CGFloat
        let right: CGFloat
        
        /// 获取当前安全区域（使用缓存确保一致性）
        static func current() throws -> SafeAreaInsets {
            try ReaderLayoutCalculator.currentWindowMetrics().safeArea
        }
    }
    
    /// 获取屏幕尺寸（使用缓存确保一致性）
    static func getScreenBounds() throws -> CGRect {
        try currentWindowMetrics().bounds
    }

    /// 冷启动时等待真实窗口。事件订阅先于采样，避免漏掉窗口就绪通知。
    static func waitForWindowMetrics() async throws {
        try Task.checkCancellation()
        if (try? currentWindowMetrics()) != nil { return }
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let names = [UIWindow.didBecomeKeyNotification, UIWindow.didBecomeVisibleNotification,
                     UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification]
        let observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                continuation.yield(())
            }
        }
        defer {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            continuation.finish()
        }
        try Task.checkCancellation()
        if (try? currentWindowMetrics()) != nil { return }
        for await _ in events {
            try Task.checkCancellation()
            if (try? currentWindowMetrics()) != nil { return }
        }
        throw CancellationError()
    }
    
    /// 刷新缓存（当屏幕旋转或尺寸变化时调用）
    static func invalidateCache() {
        windowMetricsCache.invalidate()
    }
    
    /// 布局结果
    struct LayoutResult {
        let screenBounds: CGRect
        let safeArea: SafeAreaInsets
        let leftPageMargin: CGFloat
        let rightPageMargin: CGFloat
        let contentWidth: CGFloat
        let contentX: CGFloat
        
        // 章节标题区域（仅首页）
        let chapterTitleFrame: CGRect
        let chapterTitleVisible: Bool
        
        // 正文内容区域
        let contentFrame: CGRect
        
        /// 内容区域高度（用于分页计算）
        var contentHeight: CGFloat {
            return contentFrame.height
        }
    }
    
    // MARK: - 布局缓存（首页/非首页各缓存一份，settings 变化时失效）
    private static var cachedFirstPageLayout: LayoutResult?
    private static var cachedNormalPageLayout: LayoutResult?
    private static var cachedLayoutKey: LayoutCacheKey?
    
    private struct LayoutCacheKey: Equatable {
        let boundsWidth: CGFloat
        let boundsHeight: CGFloat
        let safeTop: CGFloat
        let safeBottom: CGFloat
        let leftPageMargin: CGFloat
        let rightPageMargin: CGFloat
        let topInsetExtra: CGFloat
        let bottomInsetExtra: CGFloat
        let chapterTitleEnabled: Bool
        let chapterTitle: String
        let fontFamily: String
        let chapterTitleIsHTML: Bool
        let chapterTitleFontSize: CGFloat
        let chapterTitleFontWeight: String
    }
    
    /// 清除布局缓存（settings 变化时调用）
    static func invalidateLayoutCache() {
        cachedFirstPageLayout = nil
        cachedNormalPageLayout = nil
        cachedLayoutKey = nil
        // 注意：不清除 ChapterTitleHeightCache，它独立于布局缓存
    }
    
    /// 计算布局
    static func calculateLayout(
        isFirstPage: Bool,
        chapterTitleConfig: ChapterTitleConfig,
        leftPageMargin: CGFloat,
        rightPageMargin: CGFloat,
        topInsetExtra: CGFloat = 0,
        bottomInsetExtra: CGFloat = 0,
        screenBounds: CGRect? = nil,
        chapterTitle: String = "",
        fontFamily: String = "System"
    ) throws -> LayoutResult {
        // 使用缓存的屏幕尺寸确保一致性
        let bounds = try screenBounds ?? getScreenBounds()
        let safeArea = try SafeAreaInsets.current()
        
        // 缓存命中检查
        let key = LayoutCacheKey(
            boundsWidth: bounds.width,
            boundsHeight: bounds.height,
            safeTop: safeArea.top,
            safeBottom: safeArea.bottom,
            leftPageMargin: leftPageMargin,
            rightPageMargin: rightPageMargin,
            topInsetExtra: topInsetExtra,
            bottomInsetExtra: bottomInsetExtra,
            chapterTitleEnabled: chapterTitleConfig.isEnabled,
            chapterTitle: chapterTitle,
            fontFamily: fontFamily,
            chapterTitleIsHTML: chapterTitleConfig.isHTMLMode,
            chapterTitleFontSize: chapterTitleConfig.fontSize,
            chapterTitleFontWeight: chapterTitleConfig.fontWeight
        )
        if key == cachedLayoutKey {
            if isFirstPage, let cached = cachedFirstPageLayout { return cached }
            if !isFirstPage, let cached = cachedNormalPageLayout { return cached }
        } else {
            // 参数变化，清除旧缓存
            cachedFirstPageLayout = nil
            cachedNormalPageLayout = nil
            cachedLayoutKey = key
        }
        
        let leftMargin = leftPageMargin
        let rightMargin = rightPageMargin

        let contentWidth = bounds.width - leftMargin - rightMargin
        let contentX = leftMargin
        
        // 应用额外边距（百分比映射）
        // -100% = 扩展到屏幕边缘（忽略安全区），0% = 安全区边缘
        // +100% = 向内缩进，以屏幕高度 10% 为基准确保充足调节范围
        let topBase = max(safeArea.top, bounds.height * 0.1)
        let bottomBase = max(safeArea.bottom, bounds.height * 0.1)
        let topOffset = topInsetExtra / 100.0 * topBase
        let bottomOffset = bottomInsetExtra / 100.0 * bottomBase
        // 正文与安全区边缘的缓冲距离，为页眉/页脚 widget 预留空间
        // 顶部：widget 在 safeTop+2 处，20pt 缓冲足够
        // 底部：widget 在 safeBottom+8 处，需要更多缓冲避免贴紧
        let topSafetyPadding: CGFloat = 20
        let bottomSafetyPadding: CGFloat = 28
        var currentY = safeArea.top + topOffset + topSafetyPadding
        let bottomLimit = bounds.height - safeArea.bottom - bottomOffset - bottomSafetyPadding
        
        // 计算章节标题（仅首页）
        let chapterTitleVisible = isFirstPage && chapterTitleConfig.isEnabled
        var chapterTitleFrame = CGRect.zero
        if chapterTitleVisible {
            // 上方间距：在标题区域之前留出空间
            currentY += chapterTitleConfig.topSpacing
            let titleHeight: CGFloat
            if chapterTitleConfig.isHTMLMode {
                // CSS 模式只接受实测高度，不用配置中的画布高度代替排版结果。
                let cacheKey = ChapterTitleHeightCache.cacheKey(
                    templateHash: chapterTitleConfig.renderHash(fontFamily: fontFamily),
                    title: chapterTitle, width: contentWidth)
                guard let measuredHeight = ChapterTitleHeightCache.shared.measuredHeight(for: cacheKey) else {
                    throw ReaderPaginationError.titleNotMeasured
                }
                titleHeight = measuredHeight
            } else {
                // 原生模式：根据字体和内容动态计算
                let titleFont = chapterTitleConfig.resolvedUIFont(fontFamily: fontFamily)
                let maxTitleWidth = contentWidth
                let maxTitleLines = chapterTitleConfig.showFullTitle ? 0 : chapterTitleConfig.maxLines
                let titleText = chapterTitle.isEmpty ? " " : chapterTitle
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = chapterTitleConfig.textAlignment
                paragraphStyle.lineBreakMode = ReaderTextLayout.bodyLineBreakMode
                paragraphStyle.lineBreakStrategy = ReaderTextLayout.bodyLineBreakStrategy
                let constraintSize = CGSize(width: maxTitleWidth, height: maxTitleLines > 0 ? titleFont.lineHeight * CGFloat(maxTitleLines) + 4 : .greatestFiniteMagnitude)
                let boundingRect = (titleText as NSString).boundingRect(
                    with: constraintSize,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: [
                        .font: titleFont,
                        .paragraphStyle: paragraphStyle
                    ],
                    context: nil
                )
                titleHeight = ceil(boundingRect.height)
            }
            chapterTitleFrame = CGRect(x: contentX, y: currentY, width: contentWidth, height: titleHeight)
            currentY += titleHeight + chapterTitleConfig.bottomSpacing
        }
        
        // 计算内容区域。页眉/页脚由 LayoutWidget 自由定位系统单独渲染。
        let contentHeight = bottomLimit - currentY
        guard contentWidth.isFinite, contentHeight.isFinite,
              contentWidth > 0, contentHeight > 0 else {
            throw ReaderPaginationError.invalidContentArea
        }
        let contentFrame = CGRect(x: contentX, y: currentY, width: contentWidth, height: contentHeight)
        
        let result = LayoutResult(
            screenBounds: bounds,
            safeArea: safeArea,
            leftPageMargin: leftMargin,
            rightPageMargin: rightMargin,
            contentWidth: contentWidth,
            contentX: contentX,
            chapterTitleFrame: chapterTitleFrame,
            chapterTitleVisible: chapterTitleVisible,
            contentFrame: contentFrame
        )
        
        // 缓存结果
        if isFirstPage {
            cachedFirstPageLayout = result
        } else {
            cachedNormalPageLayout = result
        }
        
        return result
    }
    
    /// 快速获取内容区域尺寸（用于分页）
    static func getContentAreaSize(
        isFirstPage: Bool,
        chapterTitleConfig: ChapterTitleConfig,
        leftPageMargin: CGFloat,
        rightPageMargin: CGFloat,
        topInsetExtra: CGFloat = 0,
        bottomInsetExtra: CGFloat = 0,
        screenBounds: CGRect? = nil,
        chapterTitle: String = "",
        fontFamily: String = "System"
    ) throws -> CGSize {
        let layout = try calculateLayout(
            isFirstPage: isFirstPage,
            chapterTitleConfig: chapterTitleConfig,
            leftPageMargin: leftPageMargin,
            rightPageMargin: rightPageMargin,
            topInsetExtra: topInsetExtra,
            bottomInsetExtra: bottomInsetExtra,
            screenBounds: screenBounds,
            chapterTitle: chapterTitle,
            fontFamily: fontFamily
        )
        return CGSize(width: layout.contentWidth, height: layout.contentHeight)
    }
}

// MARK: - 预设布局模板

enum ReaderLayoutTemplate: String, CaseIterable, Codable {
    case classic = "经典"
    case minimal = "简约"
    case detailed = "详细"
    case custom = "自定义"
    
    var displayName: String {
        return self.rawValue
    }

    var icon: String {
        switch self {
        case .classic: return "book"
        case .minimal: return "rectangle.portrait"
        case .detailed: return "list.bullet.rectangle"
        case .custom: return "slider.horizontal.3"
        }
    }

    /// 该预设对应的 LayoutWidget 数组（直接用于替换 settings.layoutWidgets）
    func presetWidgets(screenHeight: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) -> [LayoutWidget] {
        let topY = (safeTop + 2) / screenHeight
        let bottomY = (screenHeight - safeBottom - 8) / screenHeight

        switch self {
        case .classic:
            return LayoutWidget.defaultWidgets(screenHeight: screenHeight, safeTop: safeTop, safeBottom: safeBottom)
        case .minimal:
            return [
                LayoutWidget(item: .bookName, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.3, pageScope: .firstPageOnly, textAlignment: .left),
                LayoutWidget(item: .chapterTitle, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.3, pageScope: .normalPageOnly, textAlignment: .left),
                LayoutWidget(item: .pageProgress, xPercent: 0.50, yPercent: bottomY, fontSize: 12, opacity: 0.3, pageScope: .firstPageOnly, textAlignment: .center),
                LayoutWidget(item: .pageProgress, xPercent: 0.50, yPercent: bottomY, fontSize: 12, opacity: 0.3, pageScope: .normalPageOnly, textAlignment: .center),
            ]
        case .detailed:
            return [
                // 首页
                LayoutWidget(item: .bookName, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .left),
                LayoutWidget(item: .chapterCount, xPercent: 0.50, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .center),
                LayoutWidget(item: .currentTime, xPercent: 0.92, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .right),
                LayoutWidget(item: .batteryLevel, xPercent: 0.06, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .left),
                LayoutWidget(item: .pageProgress, xPercent: 0.50, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .center),
                LayoutWidget(item: .totalProgress, xPercent: 0.94, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .firstPageOnly, textAlignment: .right),
                // 正文页
                LayoutWidget(item: .chapterTitle, xPercent: 0.08, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .left),
                LayoutWidget(item: .chapterCount, xPercent: 0.50, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .center),
                LayoutWidget(item: .currentTime, xPercent: 0.92, yPercent: topY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .right),
                LayoutWidget(item: .batteryLevel, xPercent: 0.06, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .left),
                LayoutWidget(item: .pageProgress, xPercent: 0.50, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .center),
                LayoutWidget(item: .totalProgress, xPercent: 0.94, yPercent: bottomY, fontSize: 12, opacity: 0.4, pageScope: .normalPageOnly, textAlignment: .right),
            ]
        case .custom:
            return LayoutWidget.defaultWidgets(screenHeight: screenHeight, safeTop: safeTop, safeBottom: safeBottom)
        }
    }

}

// MARK: - 阅读时长追踪器

@MainActor
class ReadingDurationTracker {
    static let shared = ReadingDurationTracker()

    /// 使用 systemUptime 替代 Date()，不受系统时钟调整影响
    private var activeSegmentStartUptime: TimeInterval?
    /// 累计时长使用 Double，避免每次 pause/resume 的 Int 截断丢失小数
    private var accumulatedDuration: TimeInterval = 0

    /// 当前会话关联的书籍信息
    private var currentBookFingerprint: String?
    private var currentBookName: String?

    /// 当前会话翻页计数
    private var sessionPageCount: Int = 0
    /// 当前会话章节变更计数
    private var sessionChapterCount: Int = 0
    /// 当前会话累计阅读字符数
    private var sessionCharCount: Int = 0

    /// 上次增量保存时的倒计值（用于计算增量 delta）
    private var lastSavedDurationSeconds: Int = 0
    private var lastSavedPageCount: Int = 0
    private var lastSavedChapterCount: Int = 0
    private var lastSavedCharCount: Int = 0

    /// 页面翻页时间记录（用于估算阅读速度，此处使用 uptime 以免时钟偏移）
    private var pageUptimes: [TimeInterval] = []
    private let maxTimestampCount = 20

    /// 定时保存 timer（60 秒周期），防崩溃丢数据
    private var periodicSaveTimer: Timer?

    private var currentAccumulatedDurationSeconds: Int {
        Int(currentAccumulatedDuration)
    }

    private var currentAccumulatedDuration: TimeInterval {
        var total = accumulatedDuration
        if let start = activeSegmentStartUptime {
            total += max(0, ProcessInfo.processInfo.systemUptime - start)
        }
        return total
    }

    var isActivelyTracking: Bool {
        currentBookFingerprint != nil && activeSegmentStartUptime != nil
    }

    private init() {}

    func startSession(bookFingerprint: String, bookName: String) {
        activeSegmentStartUptime = ProcessInfo.processInfo.systemUptime
        accumulatedDuration = 0
        currentBookFingerprint = bookFingerprint
        currentBookName = bookName
        sessionPageCount = 0
        sessionChapterCount = 0
        sessionCharCount = 0
        lastSavedDurationSeconds = 0
        lastSavedPageCount = 0
        lastSavedChapterCount = 0
        lastSavedCharCount = 0
        pageUptimes.removeAll()
        startPeriodicSave()
    }

    func endSession() {
        stopPeriodicSave()
        // 保存剩余未写入的增量数据
        saveIncremental()

        activeSegmentStartUptime = nil
        accumulatedDuration = 0
        currentBookFingerprint = nil
        currentBookName = nil
        sessionPageCount = 0
        sessionChapterCount = 0
        sessionCharCount = 0
        lastSavedDurationSeconds = 0
        lastSavedPageCount = 0
        lastSavedChapterCount = 0
        lastSavedCharCount = 0
        pageUptimes.removeAll()
    }

    func pauseSession() {
        guard let start = activeSegmentStartUptime else { return }
        accumulatedDuration += max(0, ProcessInfo.processInfo.systemUptime - start)
        activeSegmentStartUptime = nil
    }

    func resumeSession() {
        guard currentBookFingerprint != nil, activeSegmentStartUptime == nil else { return }
        activeSegmentStartUptime = ProcessInfo.processInfo.systemUptime
    }

    /// 增量保存统计数据（仅保存自上次保存后的新增量）
    /// 在 saveProgress 时调用，确保 App 崩溃/被杀也不丢失数据
    func saveIncremental() {
        guard let fingerprint = currentBookFingerprint,
              let name = currentBookName else { return }

        let totalDuration = currentAccumulatedDurationSeconds
        let deltaDuration = totalDuration - lastSavedDurationSeconds
        let deltaPages = sessionPageCount - lastSavedPageCount
        let deltaChapters = sessionChapterCount - lastSavedChapterCount
        let deltaChars = sessionCharCount - lastSavedCharCount

        // 至少有 1 秒新增时长才写入
        guard deltaDuration > 0 else { return }

        lastSavedDurationSeconds = totalDuration
        lastSavedPageCount = sessionPageCount
        lastSavedChapterCount = sessionChapterCount
        lastSavedCharCount = sessionCharCount

        ReadingStatisticsService.shared.recordSession(
            bookFingerprint: fingerprint,
            bookName: name,
            durationSeconds: deltaDuration,
            pageCount: deltaPages,
            chapterCount: deltaChapters,
            estimatedCharCount: deltaChars
        )
    }

    /// 记录翻页时间及该页字符数
    func recordPageTurn(charCount: Int = 0) {
        guard isActivelyTracking else { return }
        sessionPageCount += 1
        sessionCharCount += charCount
        pageUptimes.append(ProcessInfo.processInfo.systemUptime)
        if pageUptimes.count > maxTimestampCount {
            pageUptimes.removeFirst()
        }
    }

    /// 记录章节变更
    func recordChapterChange() {
        guard isActivelyTracking else { return }
        sessionChapterCount += 1
    }

    /// 当前会话阅读时长（秒）
    var currentSessionSeconds: Int {
        currentAccumulatedDurationSeconds
    }

    /// 当前会话阅读时长（分钟）
    var currentSessionMinutes: Int {
        currentAccumulatedDurationSeconds / 60
    }

    /// 估算每页阅读时间（秒），基于最近翻页速度
    var estimatedSecondsPerPage: Double? {
        guard pageUptimes.count >= 3 else { return nil }
        let recent = pageUptimes.suffix(10)
        guard let first = recent.first, let last = recent.last else { return nil }
        let totalTime = last - first
        let pageCount = Double(recent.count - 1)
        let avgTime = totalTime / pageCount
        // 过滤掉不合理的值（小于 3 秒或大于 10 分钟）
        guard avgTime > 3 && avgTime < 600 else { return nil }
        return avgTime
    }

    /// 估算剩余阅读时间（分钟）
    func estimateRemainingMinutes(remainingPages: Int) -> Int? {
        guard let secPerPage = estimatedSecondsPerPage else { return nil }
        let totalSeconds = secPerPage * Double(remainingPages)
        return Int(totalSeconds / 60)
    }

    // MARK: - 定时保存

    private func startPeriodicSave() {
        stopPeriodicSave()
        periodicSaveTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.saveIncremental()
                ListeningDurationTracker.shared.saveIncremental()
            }
        }
    }

    private func stopPeriodicSave() {
        periodicSaveTimer?.invalidate()
        periodicSaveTimer = nil
    }
}

// MARK: - 听书时长追踪器

@MainActor
class ListeningDurationTracker {
    static let shared = ListeningDurationTracker()

    /// 使用 systemUptime 替代 Date()，不受系统时钟调整影响
    private var segmentStartUptime: TimeInterval?
    private var currentBookFingerprint: String?
    private var currentBookName: String?
    /// 当前会话中已保存过的累计听书秒数
    private var savedListeningSeconds: Int = 0
    /// 累计时长使用 Double，避免 Int 截断丢失小数
    private var accumulatedDuration: TimeInterval = 0

    private var currentAccumulatedSeconds: Int {
        Int(currentAccumulatedDuration)
    }

    private var currentAccumulatedDuration: TimeInterval {
        var total = accumulatedDuration
        if let start = segmentStartUptime {
            total += max(0, ProcessInfo.processInfo.systemUptime - start)
        }
        return total
    }

    private init() {}

    /// 开始听书计时（在 TTS/AudioBook play 时调用）
    func startSession(bookFingerprint: String, bookName: String) {
        if currentBookFingerprint == bookFingerprint {
            currentBookName = bookName
            if segmentStartUptime == nil {
                segmentStartUptime = ProcessInfo.processInfo.systemUptime
            }
            return
        }
        // 如果已有不同书的 session，先结束
        if currentBookFingerprint != nil && currentBookFingerprint != bookFingerprint {
            endSession()
        }
        currentBookFingerprint = bookFingerprint
        currentBookName = bookName
        segmentStartUptime = ProcessInfo.processInfo.systemUptime
        savedListeningSeconds = 0
        accumulatedDuration = 0
    }

    /// 暂停听书（pause 时调用，累计本段时长）
    func pauseSession() {
        guard let start = segmentStartUptime else { return }
        accumulatedDuration += max(0, ProcessInfo.processInfo.systemUptime - start)
        segmentStartUptime = nil
    }

    /// 恢复听书（resume 时调用）
    func resumeSession() {
        guard currentBookFingerprint != nil, segmentStartUptime == nil else { return }
        segmentStartUptime = ProcessInfo.processInfo.systemUptime
    }

    /// 结束听书并保存全部数据
    func endSession() {
        saveIncremental()
        segmentStartUptime = nil
        currentBookFingerprint = nil
        currentBookName = nil
        savedListeningSeconds = 0
        accumulatedDuration = 0
    }

    /// 增量保存（在 saveProgress 或定时保存时调用）
    func saveIncremental() {
        guard let fingerprint = currentBookFingerprint,
              let name = currentBookName else { return }

        let total = currentAccumulatedSeconds
        let delta = total - savedListeningSeconds
        guard delta > 0 else { return }

        savedListeningSeconds = total

        ReadingStatisticsService.shared.recordListeningSession(
            bookFingerprint: fingerprint,
            bookName: name,
            listeningSeconds: delta
        )
    }

    /// 当前会话已听秒数
    var currentSessionSeconds: Int {
        currentAccumulatedSeconds
    }

    /// 当前会话已听分钟数
    var currentSessionMinutes: Int {
        currentAccumulatedSeconds / 60
    }

    /// 是否正在计时
    var isTracking: Bool {
        currentBookFingerprint != nil
    }

    /// 是否处于活跃播放计时中
    var isActivelyTracking: Bool {
        segmentStartUptime != nil
    }

    /// 是否存在已暂停的听书会话
    var isPaused: Bool {
        currentBookFingerprint != nil && segmentStartUptime == nil
    }
}
