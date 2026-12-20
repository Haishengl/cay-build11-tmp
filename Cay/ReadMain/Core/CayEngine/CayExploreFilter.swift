import Foundation

// MARK: - Cay 发现源判定
//
// 发现页「哪些书源该显示」的唯一判定实现。
// 之前这段逻辑写在 ExploreView 里，自动化验证脚本无法复用，
// 导致「过滤条件改了但实际没生效」这类问题很难被发现。
//
// 判定规则（Cay Source v1）：
//   1. 顶层没有 enabledExplore 字段 → 视为启用；显式 false 才关闭。
//   2. 至少有一个 explore 入口，且该入口的 request URL 非空。
//   3. 该入口具备可执行的列表/解析规则：list / parse / call / fields 任一非空。

nonisolated enum CayExploreFilter {

    /// 判定单个书源是否应出现在发现页。
    /// - Returns: 通过时返回 nil，不通过时返回被过滤的原因（便于诊断）。
    static func rejectionReason(for source: BookSource) -> String? {
        guard source.enabledExplore != false else {
            return "enabledExplore=false"
        }
        guard let entries = source.explore, !entries.isEmpty else {
            return "no-explore-entries"
        }
        var sawEntry = false
        for entry in entries {
            sawEntry = true
            let url = entry.operation.request?.urlString ?? ""
            if url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            if hasListRule(entry.operation) {
                return nil
            }
        }
        return sawEntry ? "no-executable-list-rule" : "no-explore-entries"
    }

    /// 书源是否应出现在发现页。
    static func isDiscoverable(_ source: BookSource) -> Bool {
        rejectionReason(for: source) == nil
    }

    /// 该操作是否具备可执行的列表/解析规则。
    private static func hasListRule(_ op: CayOperation) -> Bool {
        if let list = op.listText, !list.isEmpty { return true }
        if let parse = op.parse, !parse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let call = op.call, !call.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if !(op.fields?.isEmpty ?? true) { return true }
        return false
    }
}
