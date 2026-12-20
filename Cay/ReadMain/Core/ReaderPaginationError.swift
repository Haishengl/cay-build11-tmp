import Foundation

nonisolated enum ReaderPaginationError: LocalizedError, Equatable {
    case windowUnavailable
    case titleNotMeasured
    case invalidContentArea
    case lineDoesNotFit
    case textLayoutUnavailable
    case invalidTextRange

    var errorDescription: String? {
        switch self {
        case .windowUnavailable: "阅读窗口尚未就绪"
        case .titleNotMeasured: "章节标题尚未完成测量"
        case .invalidContentArea: "正文区域无效，请检查阅读边距和标题高度"
        case .lineDoesNotFit: "正文区域无法容纳一行内容，请调整字号、边距或图片尺寸"
        case .textLayoutUnavailable: "正文排版失败，未生成分页"
        case .invalidTextRange: "正文排版范围异常，未生成分页"
        }
    }
}
