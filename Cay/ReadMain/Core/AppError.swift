import Foundation

/// 统一应用错误枚举
/// 用于替代 `try?` 静默吞错，提供可追踪的错误信息
enum AppError: LocalizedError {
    
    // MARK: - 存储错误
    case encodingFailed(type: String)
    case fileWriteFailed(path: String, underlying: Error)
    case fileReadFailed(path: String, underlying: Error)
    case directoryCreateFailed(path: String, underlying: Error)
    
    // MARK: - 网络错误
    case networkUnavailable
    case requestTimeout
    case requestCancelled
    case sslError(underlying: Error)
    case invalidResponse(statusCode: Int)
    case networkError(underlying: Error)
    
    // MARK: - 数据解析错误
    case decodingFailed(type: String, underlying: Error)
    case invalidData(description: String)
    
    // MARK: - 配置/业务错误
    case sourceNotFound(url: String)
    case chapterNotFound(index: Int)
    case ruleParsingFailed(rule: String, reason: String)

    private static func badURLMessage(for error: URLError) -> String {
        let userInfo = (error as NSError).userInfo
        guard let url = userInfo[NSURLErrorFailingURLErrorKey] as? URL,
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host,
              !host.isEmpty else {
            return "无效的URL"
        }

        return "目标站点连接异常"
    }
    
    var errorDescription: String? {
        switch self {
        case .encodingFailed(let type):
            return "编码失败: \(type)"
        case .fileWriteFailed(let path, let error):
            return "文件写入失败[\(path)]: \(error.localizedDescription)"
        case .fileReadFailed(let path, let error):
            return "文件读取失败[\(path)]: \(error.localizedDescription)"
        case .directoryCreateFailed(let path, let error):
            return "创建目录失败[\(path)]: \(error.localizedDescription)"
        case .networkUnavailable:
            return "无网络连接"
        case .requestTimeout:
            return "超时"
        case .requestCancelled:
            return "已取消"
        case .sslError:
            return "SSL证书错误"
        case .invalidResponse(let code):
            return "无效响应: HTTP \(code)"
        case .networkError(let error):
            let message = error.localizedDescription
            if let urlError = error as? URLError {
                switch urlError.code {
                case .cannotFindHost: return "找不到主机"
                case .cannotConnectToHost: return "无法连接服务器"
                case .networkConnectionLost: return "网络连接丢失"
                case .badURL: return Self.badURLMessage(for: urlError)
                default: break
                }
            }
            if message.localizedCaseInsensitiveContains("timed out") || message.contains("-1001") {
                return "超时"
            }
            return "网络错误: \(message)"
        case .decodingFailed(let type, let error):
            return "解码失败[\(type)]: \(error.localizedDescription)"
        case .invalidData(let desc):
            return "无效数据: \(desc)"
        case .sourceNotFound(let url):
            return "配置不存在: \(url)"
        case .chapterNotFound(let index):
            return "章节不存在: 第\(index)章"
        case .ruleParsingFailed(let rule, let reason):
            return "规则解析失败[\(rule)]: \(reason)"
        }
    }
}
