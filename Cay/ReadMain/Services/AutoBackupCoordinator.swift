import Foundation

/// 自动备份协调器：在 App 进入后台时判断是否需要触发备份
@MainActor
enum AutoBackupCoordinator {

    /// 检查自动备份条件并在满足时触发。在 didEnterBackground 调用。
    static func triggerIfDue() {
        let prefs = BackupSyncPreferences.shared
        let frequency = prefs.autoBackupFrequency
        guard frequency != .never else { return }

        let controller = CloudSyncController.shared
        guard !controller.isBusy else { return }

        let store = BackupDestinationStore.shared

        // 备份目的地只有 WebDAV 网盘；未配置网盘时不做任何事。
        guard let config = store.activeWebDAVConfig else { return }

        guard frequency.isDue(lastBackup: prefs.lastAutoBackupDate) else { return }

        // 触发备份
        let categories = prefs.enabled
        let displayName = store.activeDisplayName

        controller.backup(
            displayName: displayName,
            config: config,
            categories: categories
        )
    }
}
