import Foundation
import Observation

// MARK: - WebDAV 配置

/// 一个 WebDAV 网盘配置项
nonisolated struct WebDAVConfig: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    /// 展示名称（如「坚果云」）
    var name: String
    /// 服务器地址（WebDAV 根，如 https://dav.jianguoyun.com/dav/）
    var url: String
    var username: String
    /// 注意：按产品决定以明文存储于 UserDefaults
    var password: String
    /// 备份存放的子目录（相对 url，默认 "cay"）
    var directory: String

    init(
        id: UUID = UUID(),
        name: String = "",
        url: String = "",
        username: String = "",
        password: String = "",
        directory: String = "cay"
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.username = username
        self.password = password
        self.directory = directory
    }

    /// 备份数据树在远端的根目录 URL：<url>/<directory>/
    var remoteRootURL: URL? {
        guard var base = URL(string: url.trimmingCharacters(in: .whitespaces)) else { return nil }
        // 规范化：确保以目录形式结尾
        let dir = directory.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
        if !dir.isEmpty {
            base = base.appendingPathComponent(dir, isDirectory: true)
        }
        return base
    }

    var displayName: String {
        name.isEmpty ? (URL(string: url)?.host ?? "WebDAV") : name
    }
}

// MARK: - 目的地存储

/// 管理可用的备份目的地（用户添加的 WebDAV 网盘），以及当前激活项
///
/// Cay 3.0 起备份只走 WebDAV 网盘：iCloud 容器权限需要付费开发者账号的
/// provisioning profile 才能下发，重签包普遍拿不到该权限，因此整条 iCloud
/// 备份链路（含容器声明与 entitlements）已下线。
@MainActor
@Observable
final class BackupDestinationStore {
    static let shared = BackupDestinationStore()

    private static let activeKey = "BackupActiveDestination"
    private let database = AppDatabase.shared

    private(set) var webDAVConfigs: [WebDAVConfig]
    /// 当前激活的 WebDAV 配置 id；nil 表示尚未配置任何网盘。
    private(set) var activeID: UUID?

    private init() {
        // 载入 WebDAV 配置（来自 AppDatabase.app_blobs，告别 UserDefaults 大对象）
        let loadedConfigs: [WebDAVConfig]
        if let data = AppDatabase.shared.getBlob(key: AppDatabase.BlobKey.backupWebDAVConfigs),
           let decoded = try? JSONDecoder().decode([WebDAVConfig].self, from: data) {
            loadedConfigs = decoded
        } else {
            loadedConfigs = []
        }
        webDAVConfigs = loadedConfigs

        // 载入激活目的地：只认 WebDAV；历史遗留的 "icloud" 标记一律视为无激活项。
        let raw = UserDefaults.standard.string(forKey: Self.activeKey) ?? ""
        if raw.hasPrefix("webdav:"),
           let uuid = UUID(uuidString: String(raw.dropFirst("webdav:".count))),
           loadedConfigs.contains(where: { $0.id == uuid }) {
            activeID = uuid
        } else {
            activeID = loadedConfigs.first?.id
        }
    }

    // MARK: - 查询

    func config(for id: UUID) -> WebDAVConfig? {
        webDAVConfigs.first { $0.id == id }
    }

    /// 当前激活的 WebDAV 配置（未配置任何网盘时返回 nil）
    var activeWebDAVConfig: WebDAVConfig? {
        guard let activeID else { return nil }
        return config(for: activeID)
    }

    /// 当前激活目的地的展示名
    var activeDisplayName: String {
        activeWebDAVConfig?.displayName ?? "未配置网盘"
    }

    /// 判断某个网盘配置是否为当前激活项
    func isActive(_ config: WebDAVConfig) -> Bool {
        activeID == config.id
    }

    // MARK: - 修改

    /// 激活指定的 WebDAV 配置
    func setActive(_ config: WebDAVConfig) {
        activeID = config.id
        persistActive()
    }

    /// 新增或更新一个 WebDAV 配置（按 id 匹配）
    func upsert(_ config: WebDAVConfig) {
        if let idx = webDAVConfigs.firstIndex(where: { $0.id == config.id }) {
            webDAVConfigs[idx] = config
        } else {
            webDAVConfigs.append(config)
        }
        persistConfigs()
        // 首个网盘配置自动激活（原 iCloud 兜底已下线，这里补上默认目的地）。
        if activeID == nil {
            activeID = config.id
            persistActive()
        }
    }

    func remove(_ id: UUID) {
        webDAVConfigs.removeAll { $0.id == id }
        // 若删除的是当前激活项，回退到剩余的第一个配置；没有剩余则清空激活项。
        if activeID == id {
            activeID = webDAVConfigs.first?.id
            persistActive()
        }
        persistConfigs()
        // 清理该配置的增量同步状态缓存
        WebDAVClient.clearSyncState(for: id)
    }

    // MARK: - 持久化

    private func persistConfigs() {
        if let data = try? JSONEncoder().encode(webDAVConfigs) {
            try? database.setBlob(key: AppDatabase.BlobKey.backupWebDAVConfigs, data: data)
        }
    }

    private func persistActive() {
        let raw = activeID.map { "webdav:\($0.uuidString)" } ?? ""
        UserDefaults.standard.set(raw, forKey: Self.activeKey)
    }
}
