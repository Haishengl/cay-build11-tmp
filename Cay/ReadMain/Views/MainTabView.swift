import SwiftUI
import Observation

enum AppTab: String, CaseIterable, Hashable {
    case bookshelf
    case explore
    case statistics
    case settings
    case search
}

// 用于在子视图中切换 Tab
@Observable
class TabSelection {
    var selectedTab: AppTab = .bookshelf
    /// 发现页长按配置 → 搜索页单源搜索的桥接
    var pendingSingleSource: BookSource?
}

struct MainTabView: View {
    @State private var tabSelection = TabSelection()
    @State private var settingsNavigationPath = NavigationPath()
    @Environment(ReadingSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Bindable private var themeManager = AppThemeManager.shared
    private var themeColorScheme: ColorScheme {
        themeManager.effectiveColorScheme(for: colorScheme)
    }
    private var tabAppearanceSignature: String {
        [
            themeManager.currentTheme.id,
            themeColorScheme == .dark ? "dark" : "light",
            themeManager.isTabTextHidden ? "textHidden" : "textVisible",
            "\(Int(themeManager.tabIconSize.rounded()))",
            themeManager.useClassicTabBar ? "classic" : "modern",
            settings.showStatisticsTab ? "statistics" : "noStatistics"
        ].joined(separator: ":")
    }

    var body: some View {
        selectedTabRoot
            .mainTabChrome(
                tabSelection: tabSelection,
                themeManager: themeManager,
                themeColorScheme: themeColorScheme,
                settings: settings,
                tabAppearanceSignature: tabAppearanceSignature
            )
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("cay.automation.settingsTab"))) { _ in
                tabSelection.selectedTab = .settings
            }
            .task {
                guard let seq = ProcessInfo.processInfo.environment["CAY_AUTOMATION_TAB_SEQUENCE"],
                      !seq.isEmpty else { return }
                let interval = Double(ProcessInfo.processInfo.environment["CAY_AUTOMATION_TAB_INTERVAL"] ?? "4") ?? 4
                for raw in seq.split(separator: ",") {
                    guard let tab = AppTab(rawValue: raw.trimmingCharacters(in: .whitespaces)) else { continue }
                    await MainActor.run { tabSelection.selectedTab = tab }
                    try? await Task.sleep(for: .seconds(interval))
                }
            }
            #endif
    }

    @ViewBuilder
    private var selectedTabRoot: some View {
        Group {
            if themeManager.useClassicTabBar {
                nativeClassicTabView
            } else {
                nativeSearchTabView
                    .tabBarMinimizeBehavior(.onScrollDown)
            }
        }
    }
    
    // MARK: - Tab 标签生成
    
    @ViewBuilder
    private func tabLabel(_ tab: TabPage, name: String, appTab: AppTab) -> some View {
        let isSelected = tabSelection.selectedTab == appTab
        let icon = isSelected ? themeManager.selectedTabIcon(for: tab, colorScheme: themeColorScheme) : themeManager.tabIcon(for: tab, colorScheme: themeColorScheme)
        let size = themeManager.tabIconSize
        if themeManager.isTabTextHidden {
            Label {
                Text("")
            } icon: {
                icon.tabImage(size: size, displayScale: displayScale)
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel(name)
        } else {
            Label {
                Text(name)
            } icon: {
                icon.tabImage(size: size, displayScale: displayScale)
            }
        }
    }

    // MARK: - iOS 26 原生搜索 Tab
    private var nativeSearchTabView: some View {
        TabView(selection: $tabSelection.selectedTab) {
            Tab(value: .bookshelf) {
                BookshelfView()
            } label: {
                tabLabel(.bookshelf, name: "书架", appTab: .bookshelf)
            }
            
            Tab(value: .explore) {
                ExploreView()
            } label: {
                tabLabel(.explore, name: "书签", appTab: .explore)
            }
            
            if settings.showStatisticsTab {
                Tab(value: .statistics) {
                    ReadingStatsView()
                } label: {
                    tabLabel(.stats, name: "统计", appTab: .statistics)
                }
            }
            
            Tab(value: .settings) {
                SettingsView(navigationPath: $settingsNavigationPath)
            } label: {
                tabLabel(.settings, name: "设置", appTab: .settings)
            }
            
            Tab(value: .search, role: .search) {
                SearchView()
            } label: {
                tabLabel(.search, name: "搜索", appTab: .search)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
    
    // MARK: - iOS 26 原生经典 Tab
    private var nativeClassicTabView: some View {
        TabView(selection: $tabSelection.selectedTab) {
            BookshelfView()
                .tabItem {
                    tabLabel(.bookshelf, name: "书架", appTab: .bookshelf)
                }
                .tag(AppTab.bookshelf)
            
            ExploreView()
                .tabItem {
                    tabLabel(.explore, name: "书签", appTab: .explore)
                }
                .tag(AppTab.explore)
            
            if settings.showStatisticsTab {
                ReadingStatsView()
                    .tabItem {
                        tabLabel(.stats, name: "统计", appTab: .statistics)
                    }
                    .tag(AppTab.statistics)
            }
            
            SettingsView(navigationPath: $settingsNavigationPath)
                .tabItem {
                    tabLabel(.settings, name: "设置", appTab: .settings)
                }
                .tag(AppTab.settings)
            
            SearchView()
                .tabItem {
                    tabLabel(.search, name: "搜索", appTab: .search)
                }
                .tag(AppTab.search)
        }
    }
}

#Preview {
    MainTabView()
        .environment(SourceService.shared)
        .environment(BookService.shared)
        .environment(LocalBookService.shared)
        .environment(ReadingSettings.shared)
        .environment(ChapterCacheService.shared)
        .environment(AppErrorPresenter.shared)
        .environment(ReadingStatisticsService.shared)
}
