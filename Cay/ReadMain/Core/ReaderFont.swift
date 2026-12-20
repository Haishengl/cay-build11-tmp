import SwiftUI

// MARK: - 主题感知字体扩展

extension Font {
    /// 主题感知字体（指定大小）：自动使用当前主题的自定义字体
    static func themed(size: CGFloat, weight: Weight = .regular, design: Design? = nil) -> Font {
        if let family = AppThemeManager.shared.fontFamily, family != "System" {
            return Font.custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: design ?? .default)
    }
    
    /// 主题感知字体（语义样式）：自动使用当前主题的自定义字体
    static func themed(_ style: TextStyle) -> Font {
        if let family = AppThemeManager.shared.fontFamily, family != "System" {
            return Font.custom(family, size: style.defaultPointSize, relativeTo: style)
        }
        return .system(style)
    }
    
    // MARK: - 阅读界面 UI 字体
    
    /// 阅读界面 UI 字体（指定大小）：根据设置跟随外观主题字体或阅读字体
    static func readerUI(size: CGFloat, weight: Weight = .regular, design: Design? = nil) -> Font {
        let settings = ReadingSettings.shared
        if settings.readerUIFollowAppFont {
            return .themed(size: size, weight: weight, design: design)
        }
        // 跟随阅读字体
        if settings.fontFamily != "System" {
            return Font.custom(settings.fontFamily, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: design ?? .default)
    }
    
    /// 阅读界面 UI 字体（语义样式）：根据设置跟随外观主题字体或阅读字体
    static func readerUI(_ style: TextStyle) -> Font {
        let settings = ReadingSettings.shared
        if settings.readerUIFollowAppFont {
            return .themed(style)
        }
        // 跟随阅读字体
        if settings.fontFamily != "System" {
            return Font.custom(settings.fontFamily, size: style.defaultPointSize, relativeTo: style)
        }
        return .system(style)
    }
}

private extension Font.TextStyle {
    var defaultPointSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline: 17
        case .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}
