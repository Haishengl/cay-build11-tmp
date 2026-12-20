import Foundation

// MARK: - Cay 原生发现页动作
//
// 替换旧 JVM `book.explore` action：
// - mode=action：执行发现页控件（select / button / toggle / text）绑定的 JS 动作
// - mode=clearKindsCache：清掉 JVM 侧解析出来的发现分类缓存
//
// Cay Source v1 里，发现分类就是书源 `explore[]` 条目本身，App 直接读模型得到分类，
// 不需要运行时去解析网页；因此「清分类缓存」在 Cay 侧退化为清理本地探索缓存。
// 控件动作则走 Cay 的 JS 运行时（`cay.*` 短名 API），并把筛选状态写进书源存储。

nonisolated enum CayExploreAction {

    /// 动作执行结果。
    nonisolated struct Result: Sendable {
        var infoMap: [String: String]?
        var exception: String?
    }

    /// 执行发现页控件动作。
    ///
    /// - Parameters:
    ///   - source: 书源。
    ///   - title: 控件标题（筛选器 key）。
    ///   - value: 控件当前值。
    ///   - script: 控件绑定的 JS 表达式（来自书源 `explore[]` 条目的 action 字段）。
    ///   - url: 控件绑定的 URL。
    static func run(
        source: BookSource?,
        title: String? = nil,
        value: String? = nil,
        script: String? = nil,
        url: String? = nil
    ) async -> Result {
        let eff = source ?? BookSource(id: "", name: "")
        let runner = CaySourceBridge.makeRunner(eff)

        // 1. 记录筛选状态（控件标题 → 当前值）
        var infoMap: [String: String] = [:]
        if let title, !title.isEmpty, let value {
            infoMap[title] = value
        }

        // 2. 执行绑定脚本
        var exception: String?
        if let script, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                let outcome = try await runner.runExploreActionScript(
                    script: script, title: title, value: value, url: url
                )
                if let extra = outcome.infoMap {
                    for (k, v) in extra { infoMap[k] = v }
                }
            } catch {
                exception = error.localizedDescription
            }
        } else if let url, !url.isEmpty {
            // 纯 URL 动作：交给 Cay 引擎发起请求
            do {
                try await runner.runExploreUrlAction(url: url, title: title, value: value)
            } catch {
                exception = error.localizedDescription
            }
        }

        // 3. 持久化筛选状态，供下次进入发现页时恢复
        if !infoMap.isEmpty {
            CayExploreState.shared.setInfoMap(infoMap, for: eff.id)
        }

        return Result(infoMap: infoMap.isEmpty ? nil : infoMap, exception: exception)
    }

    /// 清掉某书源的发现分类缓存。
    ///
    /// Cay 侧发现分类直接读书源模型，无需运行时缓存；这里只清本地探索缓存。
    static func clearKindsCache(sourceUrl: String? = nil, exploreUrl: String? = nil) {
        guard let sourceUrl else { return }
        CayExploreState.shared.clearInfoMap(for: sourceUrl)
    }
}

// MARK: - 发现页筛选状态存储

/// 发现页筛选状态（infoMap）的本地存储。
nonisolated final class CayExploreState: @unchecked Sendable {
    static let shared = CayExploreState()

    private let storage = LockedState<[String: [String: String]]>([:])

    private init() {}

    func setInfoMap(_ infoMap: [String: String], for sourceKey: String) {
        guard !sourceKey.isEmpty else { return }
        storage.withValue { $0[sourceKey] = infoMap }
    }

    func infoMap(for sourceKey: String) -> [String: String] {
        storage.value[sourceKey] ?? [:]
    }

    func clearInfoMap(for sourceKey: String) {
        storage.withValue { $0.removeValue(forKey: sourceKey) }
    }
}
