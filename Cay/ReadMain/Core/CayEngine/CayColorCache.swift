import SwiftUI

// MARK: - Cay 颜色缓存
//
// 引擎日志等需要按十六进制字符串取色；这里提供带缓存的实现，
// 避免重复解析（并避免引入主线程依赖）。

/// 十六进制颜色解析。
///
/// UIColor 的 extension 里不能声明 designated initializer（编译器限制），
/// 因此这里复用 `CayReaderTheme` 里的 `CayHexColor` 值类型来取色。
nonisolated enum CayHexColorParser {
    /// `#RRGGBB` / `#AARRGGBB` / `RRGGBB` → UIColor。
    static func make(_ hex: String) -> UIColor {
        CayHexColor(hexString: hex).uiColor
    }
}

/// 颜色缓存（按十六进制字符串缓存解析结果）。
nonisolated final class CayColorCacheStore: @unchecked Sendable {
    nonisolated(unsafe) static let shared = CayColorCacheStore()

    private let lock = NSLock()
    private var cache: [String: UIColor] = [:]

    func color(_ hex: String) -> UIColor {
        lock.lock()
        if let cached = cache[hex] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let value = CayHexColorParser.make(hex)

        lock.lock()
        cache[hex] = value
        lock.unlock()
        return value
    }
}

/// 颜色缓存入口。
nonisolated enum ColorCache {
    static func color(_ hex: String) -> UIColor { CayColorCacheStore.shared.color(hex) }
}
