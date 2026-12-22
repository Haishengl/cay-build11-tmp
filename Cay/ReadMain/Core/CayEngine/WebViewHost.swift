import Foundation











nonisolated protocol WebViewHost: AnyObject {
    
    
    
    
    
    
    
    func presentLogin(url: String, title: String?,
                      untilCookie: (url: String, names: [String])?) throws -> (url: String, cookies: String, html: String)
}


nonisolated struct WebViewOpenOptions {
    var url: String
    var title: String?
    
    var untilCookieURL: String?
    var untilCookieNames: [String] = []

    
    var hasUntilCookie: Bool { !untilCookieNames.isEmpty }

    
    
    static func parse(_ opts: JSONValue) throws -> WebViewOpenOptions {
        let obj: [String: JSONValue]
        if case .object(let o) = opts {
            obj = o
        } else if case .string(let s) = opts {
            obj = ["url": .string(s)]
        } else {
            throw RuleError.evaluation("cay.webview.open 需要一个 URL 字符串或 {url, title?, until?} 对象")
        }
        guard let url = obj["url"]?.stringValue, !url.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw RuleError.evaluation("cay.webview.open 缺少 url")
        }
        var options = WebViewOpenOptions(url: url)
        if let title = obj["title"]?.stringValue, !title.isEmpty { options.title = title }
        if let until = obj["until"]?.objectValue,
           let cookie = until["cookie"]?.objectValue {
            let names = (cookie["names"]?.arrayValue ?? []).compactMap { $0.stringValue }
                .filter { !$0.isEmpty }
            if !names.isEmpty {
                options.untilCookieNames = names
                
                options.untilCookieURL = cookie["url"]?.stringValue ?? url
            }
        }
        return options
    }
}
