import Foundation

// MARK: - 排序选项
enum SourceSortOption: String, CaseIterable {
    case name = "名称"
    case group = "分组"
    case enabled = "启用状态"
    case respondTime = "响应速度"
}

// MARK: - 筛选选项
enum SourceFilterOption: String, CaseIterable {
    case all = "全部"
    case enabled = "已启用"
    case disabled = "已禁用"
    case invalid = "失效"
}

// MARK: - 分组信息模型
struct SourceGroup: Identifiable {
    let id: String
    let name: String
    var sources: [BookSource]
    
    var enabledCount: Int { sources.filter { $0.enabled == true }.count }
    var disabledCount: Int { sources.count - enabledCount }
}

// MARK: - Sheet类型
enum SourceManageSheet: Identifiable {
    case importSource
    case exportSource
    case urlImport
    case batchTest
    case viewDetail(BookSource)
    case login(BookSource)
    case sourceTest(BookSource)
    case editSource(BookSource)
    case createSource
    /// 分组选择器（批量 / 单个配置移动分组）
    case groupPicker(sourceUrls: Set<String>, currentGroup: String?)
    /// 分组合并
    case groupMerge(groupName: String)
    
    var id: String {
        switch self {
        case .importSource: return "import"
        case .exportSource: return "export"
        case .urlImport: return "urlImport"
        case .batchTest: return "batchTest"
        case .viewDetail(let source): return "detail_\(source.id)"
        case .login(let source): return "login_\(source.id)"
        case .sourceTest(let source): return "test_\(source.id)"
        case .editSource(let source): return "edit_\(source.id)"
        case .createSource: return "create"
        case .groupPicker: return "groupPicker"
        case .groupMerge(let name): return "groupMerge_\(name)"
        }
    }
}
