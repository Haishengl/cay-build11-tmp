import SwiftUI

private enum SettingsRoute: Hashable {
    case sourceManage
    case ttsSources
    case mcpServer
    case replaceRules
    case chapterRules
    case readerSettings
    case fontManage
    case appTheme
    case stats
    case backup
    case cacheManage
    case other
    case about
}

struct SettingsView: View {
    @Environment(ReadingSettings.self) private var settings
    @Environment(SourceService.self) private var sourceService
    private var externalNavigationPath: Binding<NavigationPath>?
    @State private var localNavigationPath = NavigationPath()

    init(navigationPath: Binding<NavigationPath>? = nil) {
        self.externalNavigationPath = navigationPath
    }

    private var activeNavigationPath: Binding<NavigationPath> {
        externalNavigationPath ?? $localNavigationPath
    }
    
    var body: some View {
        NavigationStack(path: activeNavigationPath) {
            Group {
                settingsList
                    .navigationTitle("设置")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                settingsDestination(for: route)
            }
            .toolbarBackground(.visible, for: .tabBar)
        }
    }

    private var settingsList: some View {
        List {
            // MARK: 组 1 · 内容与解析
            settingsCardRow(topGap: 20, action: { pushSettingsRoute(.sourceManage) }) {
                settingsRowLabel("配置", systemImage: "text.book.closed") {
                    Text("\(sourceService.bookSources.count) 个")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow(topGap: 2, action: { pushSettingsRoute(.ttsSources) }) {
                settingsRowLabel("朗读", systemImage: "waveform.circle") {
                    Text("\(HttpTtsSourceRepository.shared.sources.count) 个")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow(action: { pushSettingsRoute(.mcpServer) }) {
                settingsRowLabel("MCP 服务", systemImage: "server.rack") {
                    if McpServerManager.shared.isRunning {
                        Text(":\(McpServerManager.shared.listeningPort)")
                            .appThemeText(.secondary)
                    } else {
                        Text("已关闭")
                            .appThemeText(.secondary)
                    }
                }
            }

            settingsCardRow(action: { pushSettingsRoute(.replaceRules) }) {
                settingsRowLabel("替换净化", systemImage: "text.badge.checkmark") {
                    Text("\(ReplaceRuleService.shared.rules.count) 条")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow(action: { pushSettingsRoute(.chapterRules) }) {
                settingsRowLabel("目录规则", systemImage: "list.number") {
                    Text("\(ChapterRuleManager.shared.allRules.count) 条")
                        .appThemeText(.secondary)
                }
            }

            // MARK: 组 2 · 阅读与外观
            settingsCardRow(topGap: 20, action: { pushSettingsRoute(.readerSettings) }) {
                settingsRowLabel("阅读设置", systemImage: "book.pages") {
                    Text("主题 / 显示 / 朗读")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow(action: { pushSettingsRoute(.fontManage) }) {
                settingsRowLabel("字体管理", systemImage: "textformat") {
                    Text("\(CustomFontService.shared.importedFonts.count) 个")
                        .appThemeText(.secondary)
                }
            }

            settingsCardRow(action: { pushSettingsRoute(.appTheme) }) {
                settingsRowLabel("外观主题", systemImage: "paintpalette")
            }

            settingsCardRow(action: { pushSettingsRoute(.stats) }) {
                settingsRowLabel("统计", systemImage: "chart.bar.fill") {
                    if !settings.showStatisticsTab {
                        Text("已关闭")
                            .appThemeText(.secondary)
                    }
                }
            }

            // MARK: 组 3 · 数据与系统
            settingsCardRow(topGap: 20, action: { pushSettingsRoute(.backup) }) {
                settingsRowLabel("备份与同步", systemImage: "arrow.up.to.line")
            }

            settingsCardRow(action: { pushSettingsRoute(.cacheManage) }) {
                settingsRowLabel("缓存管理", systemImage: "externaldrive")
            }

            settingsCardRow(action: { pushSettingsRoute(.other) }) {
                settingsRowLabel("高级设置", systemImage: "gearshape.2")
            }

            settingsCardRow(topGap: SettingsCardMetrics.groupTopGap, action: { pushSettingsRoute(.about) }) {
                settingsRowLabel("关于", systemImage: "info.circle")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { ColorMixedBackground().ignoresSafeArea() }
        .appThemeText(.primary)
    }

    /// 标准行内容：图标 + 标题 + 右侧内容 + chevron
    private func settingsRowLabel<Trailing: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            AppThemeSettingsLabel(title, systemImage: systemImage)

            Spacer(minLength: 8)

            trailing()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .appThemeText(.tertiary)
        }
    }

    private func settingsRowLabel(_ title: String, systemImage: String) -> some View {
        settingsRowLabel(title, systemImage: systemImage) { EmptyView() }
    }

    private func pushSettingsRoute(_ route: SettingsRoute) {
        activeNavigationPath.wrappedValue.append(route)
    }

    @ViewBuilder
    private func settingsDestination(for route: SettingsRoute) -> some View {
        switch route {
        case .sourceManage:
            SourceManageView()
        case .ttsSources:
            TtsSourceManageView()
        case .mcpServer:
            McpServerSettingsView()
        case .replaceRules:
            ReplaceRuleView()
        case .chapterRules:
            ChapterRuleSettingsView()
        case .readerSettings:
            ReaderSettingsView(presentationMode: .pushed)
        case .fontManage:
            FontManageView()
        case .appTheme:
            AppThemeSettingsView()
        case .stats:
            StatsSettingsView()
        case .backup:
            BackupView()
        case .cacheManage:
            CacheManageView()
        case .other:
            OtherSettingsView()
        case .about:
            AboutSettingsView()
        }
    }
}

#Preview {
    SettingsView()
        .environment(ReadingSettings.shared)
        .environment(ChapterCacheService.shared)
}

struct OtherSettingsView: View {
    @Environment(ReadingSettings.self) private var settings
    
    var body: some View {
        List {
            Section("搜索") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("并发线程数")
                        Spacer()
                        Text("\(settings.threadCount)")
                            .appThemeText(.secondary)
                    }
                    
                    Slider(value: Binding(
                        get: { Double(settings.threadCount) },
                        set: { settings.threadCount = Int($0) }
                    ), in: 1...32, step: 1)
                    
                    Text("同时影响搜索、目录和正文解析的并发数")
                        .font(.caption)
                        .appThemeText(.secondary)
                }
                
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("搜索自动翻页")
                        Spacer()
                        Text(settings.searchMaxPages <= 1 ? "关闭" : "\(settings.searchMaxPages) 页")
                            .appThemeText(.secondary)
                    }
                    
                    Slider(value: Binding(
                        get: { Double(settings.searchMaxPages) },
                        set: { settings.searchMaxPages = Int($0) }
                    ), in: 1...10, step: 1)
                }
                
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("超时时间")
                        Spacer()
                        Text("\(Int(settings.parsingTimeout)) 秒")
                            .appThemeText(.secondary)
                    }
                    
                    Slider(value: Binding(
                        get: { settings.parsingTimeout },
                        set: { settings.parsingTimeout = $0 }
                    ), in: 5...60, step: 5)
                }
            }
            .glassListMultiRowSection()

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("章节预缓存")
                        Spacer()
                        Text("\(settings.chapterPreloadCount) 章")
                            .appThemeText(.secondary)
                    }

                    Slider(value: Binding(
                        get: { Double(settings.chapterPreloadCount) },
                        set: { settings.chapterPreloadCount = Int($0) }
                    ), in: 0...50, step: 1)
                }
            } header: {
                Text("阅读")
            } footer: {
                Text("打开章节时提前缓存后续章节的数量，0 表示不预缓存。")
            }
            .glassListMultiRowSection()

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("自定义 User-Agent")
                    TextField("留空使用默认 UA", text: Bindable(settings).customUserAgent, axis: .vertical)
                        .font(.system(.footnote, design: .monospaced))
                        .lineLimit(2...4)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            } header: {
                Text("网络")
            } footer: {
                Text("自定义所有 HTTP 请求使用的 User-Agent 头，留空使用默认值。修改后对新请求立即生效。")
            }
            .glassListMultiRowSection()
        }
        .glassSettingsListStyle()
        .navigationTitle("高级设置")
    }
}
