import UIKit

/// 统一的"在浏览器中打开"工具
enum BrowserHelper {

    /// 判断 URL 字符串是否可在浏览器中打开（HTTP/HTTPS 或可补 scheme 的裸域名）
    nonisolated static func canOpen(_ urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // 已有 http/https scheme
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed) != nil
                || URL(string: trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") != nil
        }
        // 无 scheme 且第一段看起来像域名（含 "."）
        if !trimmed.contains("://") {
            let firstSlash = trimmed.firstIndex(of: "/") ?? trimmed.endIndex
            let host = String(trimmed[trimmed.startIndex..<firstSlash])
            return host.contains(".")
        }
        return false
    }

    /// 在外部浏览器中打开 URL 字符串。
    /// - 自动补全缺失的 scheme（`https://`）
    /// - 对含非 ASCII 字符的 URL 做百分号编码
    @MainActor
    static func open(_ urlString: String, from presenter: UIViewController? = nil) {
        var normalized = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }

        // 没有 scheme 的裸域名/路径，补全 https://
        if !normalized.contains("://") {
            normalized = "https://" + normalized
        }

        // 先直接尝试，再尝试百分号编码（处理中文等非 ASCII 字符）
        let url = URL(string: normalized) ?? URL(string: normalized.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? normalized)
        guard let url else { return }
        UIApplication.shared.open(url)
    }
}
