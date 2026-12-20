import Foundation

/// 阅读器 WebView 外壳：内联 CSS 与脚本（CSP nonce），写入 Documents 后以 file URL 加载，
/// 以便 `@font-face` 通过相对路径读取 Documents/CustomFonts 下的字体。
enum ReaderWebShell {
    enum Variant {
        /// 上下滚动与编辑器预览
        case scroll
        /// 仿真/滑动等翻页模式
        case paged

        fileprivate var fileName: String {
            switch self {
            case .scroll: ".cay-webview-reader.html"
            case .paged: ".cay-webview-paged.html"
            }
        }

        fileprivate var scripts: [String] {
            switch self {
            case .scroll: ["reader-scroll-core.js", "reader-ext.js", "reader.js"]
            case .paged: ["reader-scroll-core.js", "reader-ext.js", "reader.js", "reader-paged.js"]
            }
        }

        fileprivate var viewport: String {
            switch self {
            case .scroll: "width=device-width, initial-scale=1, viewport-fit=cover"
            case .paged: "width=device-width, initial-scale=1, maximum-scale=1"
            }
        }
    }

    enum ShellError: LocalizedError {
        case missingResource(String)

        var errorDescription: String? {
            switch self {
            case .missingResource(let name): "阅读资源缺失（\(name)）"
            }
        }
    }

    static let resourceDirectory = "ReadMain/Views/Reader/WebViewVerticalScroll/ReaderWebViewResources"

    static func resourceURL(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: nil, subdirectory: resourceDirectory)
            ?? Bundle.main.url(forResource: name, withExtension: nil)
    }

    static var documentsDirectory: URL {
        get throws {
            try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        }
    }

    /// 生成外壳 HTML 并写入 Documents，返回文件 URL。
    static func write(_ variant: Variant) throws -> URL {
        let css = try resource("reader.css")
        let scripts = try variant.scripts.map(resource).joined(separator: "\n")
            .replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
        let nonce = UUID().uuidString
        // connect-src 'none'：用户脚本可以读取正文，禁止其通过 fetch/XHR 外传。
        let csp = "script-src 'nonce-\(nonce)'; connect-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'"
        let html = """
        <!doctype html>
        <html lang="zh-Hans">
        <head>
          <meta charset="utf-8">
          <meta http-equiv="Content-Security-Policy" content="\(csp)">
          <meta name="viewport" content="\(variant.viewport)">
          <meta name="color-scheme" content="light dark">
          <style id="reader-base-css">
        \(css)
          </style>
          <style id="reader-font-face"></style>
        </head>
        <body>
          <main id="reader-root" aria-live="polite"></main>
          <script nonce="\(nonce)">
        \(scripts)
          </script>
        </body>
        </html>
        """
        var url = try documentsDirectory.appendingPathComponent(variant.fileName)
        try html.write(to: url, atomically: true, encoding: .utf8)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    private static func resource(_ name: String) throws -> String {
        guard let url = resourceURL(name) else { throw ShellError.missingResource(name) }
        return try String(contentsOf: url, encoding: .utf8)
    }
}
