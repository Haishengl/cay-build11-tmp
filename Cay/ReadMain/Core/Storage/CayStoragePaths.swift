import Foundation

/// Cay 引擎与应用的全部持久化路径标识（唯一真源）。
///
/// 这些标识历史上沿用旧引擎时代的命名，与 Cay 引擎语义已不符，现统一收敛为 Cay 前缀。
/// 本文件是全工程持久化命名的唯一真源：后续新增持久化文件一律从这里取名，
/// 不要在业务代码里散落硬编码字符串。
nonisolated enum CayStoragePaths {
    // MARK: - 目录

    /// 书源状态根目录：设备标识、书源 files/ 等。
    static let stateDirectoryName = "CayState"

    /// 书源引擎 SQLite 状态库文件名。
    static let stateStoreDatabaseName = "CayStateStore.sqlite"

    /// JS 沙箱目录，位于 Caches。
    static let jsSandboxDirectoryName = "CayJSSandbox"

    // MARK: - 备份包内文件名

    /// 备份包内的书源状态缓存文件名。
    static let kvCacheBackupName = "cay_kv_cache.json"

    /// 备份包内的登录态文件名。
    static let cookiesBackupName = "cay_cookies.json"

    /// 备份包内的书源 files/ 目录名。
    static let filesBackupName = "cay_state_files"

    // MARK: - UserDefaults 键

    /// 批量校验配置的 UserDefaults 键。
    static let sourceCheckConfigKey = "cay_source_check_config_v1"

    // MARK: - WKWebView 标识

    /// 屏蔽网络图片的内容规则标识。
    static let blockNetworkImagesRuleIdentifier = "cay_block_network_images"

    // MARK: - JS 桥接

    /// WebJS 注入脚本回传结果用的全局函数名。
    static let bridgeResultFunctionName = "__cayBridgeResult"

    /// WebJS 桥接求值请求的 prompt 前缀（注入端与拦截端必须一致）。
    static let bridgeEvalPromptPrefix = "__cayWebJsBridgeEval:"

    /// WebJS console 透传的 prompt 前缀（注入端与拦截端必须一致）。
    static let bridgeConsolePromptPrefix = "__cayWebJsConsole:"

    /// 快照元数据键，承载跨端复加密所需的 androidId。
    static let snapshotMetaKey = "__cay_meta__"

    /// 请求元数据里携带的任务标识键。
    static let requestTaskIdKey = "_cayTaskId"

    // MARK: - 目录构造

    /// Application Support 下的 Cay 状态目录。
    static var stateDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(stateDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Cay 状态 SQLite 库文件路径。
    static var stateStoreDatabaseURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Cay", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(stateStoreDatabaseName)
    }

    /// JS 沙箱目录路径（Caches 下）。
    static var jsSandboxDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(jsSandboxDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
