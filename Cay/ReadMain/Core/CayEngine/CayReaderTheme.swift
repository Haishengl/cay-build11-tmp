import SwiftUI
import UIKit

// MARK: - Cay 阅读主题（引擎内自足版）
//
// 引擎（正文分页）只需要阅读主题的颜色与明暗信息，不依赖 App 层的主题管理。
// 这里提供最小可用的主题模型：内置主题 + 自定义主题，颜色以十六进制字符串存储。

/// 十六进制颜色（RRGGBB / #RRGGBB / #AARRGGBB）。
nonisolated struct CayHexColor {
    var hexString: String

    var r: CGFloat { component(0) }
    var g: CGFloat { component(1) }
    var b: CGFloat { component(2) }
    var a: CGFloat { component(3, defaultValue: 1) }

    private func component(_ index: Int, defaultValue: CGFloat = 0) -> CGFloat {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count >= 6 else { return defaultValue }
        var chars = Array(text)
        if chars.count >= 8 { chars.removeFirst(2) } // 去掉 AA
        let hex = String(chars.prefix(6))
        var value: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&value) else { return defaultValue }
        let parts: [CGFloat] = [
            CGFloat((value & 0xFF0000) >> 16) / 255,
            CGFloat((value & 0x00FF00) >> 8) / 255,
            CGFloat(value & 0x0000FF) / 255
        ]
        return index < parts.count ? parts[index] : defaultValue
    }

    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(red: r, green: g, blue: b, opacity: a) }
}

/// Cay 阅读主题（引擎内）。
nonisolated struct CayReaderTheme: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var background: String
    var text: String
    var secondary: String
    var accent: String
    var isDark: Bool
    var builtin: Bool = true

    var backgroundColor: Color { CayHexColor(hexString: background).color }
    var textColor: Color { CayHexColor(hexString: text).color }
    var secondaryColor: Color { CayHexColor(hexString: secondary).color }
    var accentColor: Color { CayHexColor(hexString: accent).color }

    var uiTextColor: UIColor { CayHexColor(hexString: text).uiColor }
    var uiBackgroundColor: UIColor { CayHexColor(hexString: background).uiColor }
    var uiSecondaryColor: UIColor { CayHexColor(hexString: secondary).uiColor }
    var uiAccentColor: UIColor { CayHexColor(hexString: accent).uiColor }

    init(
        id: String,
        name: String,
        background: String,
        text: String,
        secondary: String = "",
        accent: String = "",
        isDark: Bool,
        builtin: Bool = true
    ) {
        self.id = id
        self.name = name
        self.background = background
        self.text = text
        self.secondary = secondary.isEmpty ? text : secondary
        self.accent = accent.isEmpty ? text : accent
        self.isDark = isDark
        self.builtin = builtin
    }

    // MARK: 内置主题

    static let builtins: [CayReaderTheme] = [
        CayReaderTheme(id: "paper", name: "纸白", background: "#F7F5F0", text: "#1D1B18",
                       secondary: "#7B756B", accent: "#2E977A", isDark: false),
        CayReaderTheme(id: "moon", name: "月白", background: "#F1F3F6", text: "#1C2026",
                       secondary: "#6E7885", accent: "#3E6E93", isDark: false),
        CayReaderTheme(id: "celadon", name: "青瓷", background: "#EDF3EE", text: "#1E2A22",
                       secondary: "#64756A", accent: "#3B7A5B", isDark: false),
        CayReaderTheme(id: "night", name: "夜阑", background: "#15181C", text: "#C8CCD2",
                       secondary: "#7A828C", accent: "#4C9AFF", isDark: true),
        CayReaderTheme(id: "oled", name: "纯黑", background: "#000000", text: "#BFC4CC",
                       secondary: "#6E747E", accent: "#3D8BFF", isDark: true)
    ]

    static func builtin(id: String) -> CayReaderTheme? {
        builtins.first { $0.id == id }
    }
}

// MARK: - Cay 翻页样式（引擎内自足）
//
// 引擎分页需要区分翻页方式；Cay 有自己的翻页实现，这里只保留引擎侧需要的枚举。

/// 正文翻页方式。
nonisolated enum PageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case curl
    case slide
    case pan
    case none
    case vscroll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .curl: return "仿真"
        case .slide: return "滑动"
        case .pan: return "平移"
        case .vscroll: return "上下滚动"
        case .none: return "无"
        }
    }
}
