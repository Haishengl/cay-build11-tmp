import SwiftUI
import Observation

// MARK: - 发现页共享 UI 宿主（筛选器 + 动作转发 + 弹窗/浏览器/路由协调）
//
// 供 ExploreSourceDetailView（列表模式）与 ExploreSourceFeedView（杂志 Feed 模式）共用。
// 所有规则解析、InfoMap 持久化与 JS 执行均 100% 委派 JVM（CayWebBookClient），
// Swift 侧只保留纯 UI 展示态与平台弹窗协调。

/// 把扁平分类列表拆分为：select 筛选器、动态动作控件、可加载分类分组
struct ExploreCategorySplit {
    var filters: [ExploreCategory] = []
    var actionControls: [ExploreCategory] = []
    var groups: [ExploreCategoryGroup] = []
}

nonisolated func _splitExploreCategories(_ allCategories: [ExploreCategory]) -> ExploreCategorySplit {
    var filters: [ExploreCategory] = []
    var controls: [ExploreCategory] = []
    var regularCategories: [ExploreCategory] = []

    for cat in allCategories {
        if cat.isPlaceholderControl { continue }
        if cat.isSelectFilter {
            filters.append(cat)
        } else if cat.isActionControl {
            controls.append(cat)
        } else if cat.isGroupHeader || cat.isListEntry {
            regularCategories.append(cat)
        }
    }

    var groups: [ExploreCategoryGroup] = []
    var currentGroupTitle = ""
    var currentCategories: [ExploreCategory] = []

    for cat in regularCategories {
        if cat.isGroupHeader {
            if !currentCategories.isEmpty {
                groups.append(ExploreCategoryGroup(title: currentGroupTitle, categories: currentCategories))
                currentCategories = []
            }
            currentGroupTitle = cat.title
        } else {
            currentCategories.append(cat)
        }
    }
    if !currentCategories.isEmpty {
        groups.append(ExploreCategoryGroup(title: currentGroupTitle, categories: currentCategories))
    }

    return ExploreCategorySplit(filters: filters, actionControls: controls, groups: groups)
}

@MainActor
@Observable
final class ExploreFilterEngine {
    let source: BookSource

    // MARK: - 筛选器与控件展示态（只读镜像 JVM infoMap）
    var filterSelections: [String: String] = [:]
    var selectFilters: [ExploreCategory] = []
    var actionControls: [ExploreCategory] = []
    var pendingTextAction: ExploreCategory?
    var pendingTextActionValue = ""

    // MARK: - 共享页面弹窗与路由态（列表页与 Feed 页共用，避免双份复制）
    var readingBook: Book?
    var selectedBook: ExploreSelectedBook?
    var showFilterSheet = false
    var showExploreSettings = false
    var loginSource: BookSource?
    var currentBrowserRequest: JSBrowserRequest?
    var openedExploreRoute: ExploreOpenRoute?
    var openedSearchRoute: ExploreSearchRoute?

    @ObservationIgnored private var pendingReadBook: Book?
    @ObservationIgnored private var lastBrowserRequest: JSBrowserRequest?
    @ObservationIgnored private var pendingBrowserRequestAfterFilterSheet: JSBrowserRequest?

    @ObservationIgnored var requestRefresh: ((_ isControlRefresh: Bool) -> Void)?
    @ObservationIgnored var onInfoMapUpdated: (() -> Void)?
    @ObservationIgnored var selectListCategory: ((ExploreCategory) -> Void)?

    init(source: BookSource) {
        self.source = source
    }

    var hasFilterBar: Bool {
        !selectFilters.isEmpty || !actionControls.isEmpty
    }

    var pendingTextActionMessage: String? {
        guard let action = pendingTextAction else { return nil }
        let currentValue = currentControlValue(for: action)
        return currentValue.isEmpty ? "输入后可用于当前书签操作" : "当前值：\(currentValue)"
    }

    // MARK: - 控件展示态更新

    func applyControls(filters: [ExploreCategory], controls: [ExploreCategory]) {
        for control in filters where filterSelections[control.title] == nil {
            filterSelections[control.title] = control.normalizedSelectValue(currentValue: nil)
        }
        for control in controls where control.isToggleAction {
            if filterSelections[control.title] == nil {
                filterSelections[control.title] = control.defaultValue ?? control.chars?.first ?? ""
            }
        }
        selectFilters = filters
        actionControls = controls
    }

    func currentControlValue(for control: ExploreCategory) -> String {
        filterSelections[control.title] ?? control.defaultValue ?? control.chars?.first ?? ""
    }

    func actionControlDisplayValue(_ control: ExploreCategory) -> String? {
        guard !control.isButtonAction else { return nil }
        let value = currentControlValue(for: control).trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { return value }
        if control.isTextAction { return "输入" }
        return nil
    }

    func actionControlIsActive(_ control: ExploreCategory) -> Bool {
        let currentValue = currentControlValue(for: control)
        if control.isTextAction {
            return !currentValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let defaultValue = control.defaultValue, !defaultValue.isEmpty {
            return currentValue != defaultValue
        }
        if let first = control.chars?.first {
            return currentValue != first
        }
        return false
    }

    // MARK: - 控件点击转发（100% 委派 JVM，不做本地乐观写回）

    func onFilterSelected(filter: ExploreCategory, value: String) {
        let action = filter.action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        runAction(
            title: filter.title,
            value: value,
            script: action.isEmpty ? nil : action,
            shouldRefreshKinds: !action.isEmpty,
            logTag: "onFilterSelected"
        )
    }

    func handleActionControlTap(_ control: ExploreCategory) {
        if control.isTextAction {
            pendingTextActionValue = currentControlValue(for: control)
            pendingTextAction = control
            return
        }

        if control.isToggleAction {
            let options = control.chars ?? []
            let current = currentControlValue(for: control)
            let nextValue: String? = options.isEmpty ? nil : {
                if let idx = options.firstIndex(of: current) {
                    return options[(idx + 1) % options.count]
                }
                return options.first
            }()
            let action = control.action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            runAction(
                title: control.title,
                value: nextValue,
                script: action.isEmpty ? nil : action,
                shouldRefreshKinds: true,
                logTag: "exploreToggle"
            )
            return
        }

        let action = control.action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !action.isEmpty {
            runAction(title: control.title, script: action, shouldRefreshKinds: true, logTag: "exploreControl")
        } else if control.isUrlActionEntry {
            executeExploreUrlAction(control)
        } else if !control.url.isEmpty {
            selectListCategory?(control)
        }
    }

    func commitPendingTextAction() {
        guard let control = pendingTextAction else { return }
        let value = pendingTextActionValue
        pendingTextAction = nil
        let action = control.action?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        runAction(
            title: control.title,
            value: value,
            script: action.isEmpty ? nil : action,
            shouldRefreshKinds: !action.isEmpty,
            logTag: "exploreTextControl"
        )
    }

    func executeExploreUrlAction(_ control: ExploreCategory) {
        runAction(title: control.title, url: control.url, shouldRefreshKinds: false, logTag: "exploreUrlAction")
    }

    private var actionTask: Task<Void, Never>?
    private var actionGeneration: UInt64 = 0

    func cancelPendingActions() {
        actionGeneration &+= 1
        actionTask?.cancel()
        actionTask = nil
    }

    private func runAction(
        title: String? = nil,
        value: String? = nil,
        script: String? = nil,
        url: String? = nil,
        shouldRefreshKinds: Bool,
        logTag: String
    ) {
        actionGeneration &+= 1
        let myGeneration = actionGeneration
        actionTask?.cancel()
        let sourceSnapshot = source
        let previousInfo = filterSelections
        actionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = await CayExploreAction.run(
                    source: sourceSnapshot,
                    title: title,
                    value: value,
                    script: script,
                    url: url
                )
                guard !Task.isCancelled, self.actionGeneration == myGeneration else { return }
                let infoChanged = res.infoMap.map { $0 != previousInfo } ?? false
                if let infoMap = res.infoMap {
                    self.filterSelections = infoMap
                }
                if let exception = res.exception, !exception.isEmpty {
                    Logger.warning("[\(logTag)] JS exception: \(exception)")
                }
                if infoChanged || shouldRefreshKinds {
                    ExploreFeedCacheStore.remove(for: sourceSnapshot)
                    ExploreListCacheStore.remove(for: sourceSnapshot)
                }
                if shouldRefreshKinds {
                    self.requestRefresh?(true)
                } else if infoChanged {
                    self.onInfoMapUpdated?()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.actionGeneration == myGeneration else { return }
                Logger.warning("[\(logTag)] action 执行失败: \(error)")
            }
        }
    }

    // MARK: - 共享平台弹窗与通知协调

    func handleReadBookFromDetail(_ book: Book) {
        pendingReadBook = book
        selectedBook = nil
    }

    func handleSelectedBookChange(_ newValue: ExploreSelectedBook?) {
        guard newValue == nil, let book = pendingReadBook else { return }
        pendingReadBook = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            self.readingBook = book
        }
    }

    func handleStartBrowserNotification(_ notification: Notification) {
        guard let request = notification.userInfo?["request"] as? JSBrowserRequest else { return }
        guard request.tryHandle(sourceKey: source.id, presentationContext: .explore) else { return }
        lastBrowserRequest = request
        switch _exploreBrowserRequestPresentationAction(isFilterSheetPresented: showFilterSheet) {
        case .presentNow:
            currentBrowserRequest = request
        case .dismissFilterThenPresent:
            pendingBrowserRequestAfterFilterSheet = request
            showFilterSheet = false
        }
    }

    func presentPendingBrowserRequestAfterFilterDismiss() {
        guard let request = pendingBrowserRequestAfterFilterSheet else { return }
        pendingBrowserRequestAfterFilterSheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard self.currentBrowserRequest == nil else { return }
            self.currentBrowserRequest = request
        }
    }

    func finishExploreBrowserRequestIfNeeded() {
        guard let request = lastBrowserRequest else { return }
        lastBrowserRequest = nil
        let action = _exploreBrowserDismissAction(presentationContext: request.presentationContext)
        Task { @MainActor in
            await request.flushCookiesAndComplete()
            if action == .reparseCategories {
                clearSourceExploreCaches()
                requestRefresh?(false)
            }
        }
    }

    func handleCayOpen(_ notification: Notification) {
        switch _exploreCayOpenAction(from: notification, source: source) {
        case .ignore:
            break
        case .login:
            showFilterSheet = false
            loginSource = source
        case .openExplore(let route):
            showFilterSheet = false
            if loginSource != nil {
                loginSource = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    self.openedExploreRoute = route
                }
            } else {
                openedExploreRoute = route
            }
        case .openSearch(let route):
            showFilterSheet = false
            openedSearchRoute = route
        case .openExternalURL(let url):
            showFilterSheet = false
            guard let target = URL(string: url),
                  let scheme = target.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                JSToastBridge.post("无法打开该链接")
                return
            }
            UIApplication.shared.open(target)
        case .openBookInfo(let selection):
            showFilterSheet = false
            selectedBook = selection
        case .toast(let message):
            JSToastBridge.post(message)
        case .unsupported(let name, let url):
            Logger.warning("[JSBridgeOpen] unsupported name=\(name) url=\(url ?? "")")
        }
    }

    func clearSourceExploreCaches() {
        let srcUrl = source.id
        CayExploreAction.clearKindsCache(sourceUrl: srcUrl)
        ExploreFeedCacheStore.remove(for: source)
        ExploreListCacheStore.remove(for: source)
    }
}
