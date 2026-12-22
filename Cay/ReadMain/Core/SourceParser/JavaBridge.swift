import Foundation

enum JSToastBridge {
    nonisolated static let notificationName = Notification.Name("JSBridgeToast")

    nonisolated static func post(_ message: String, isLong: Bool = false, type: String? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let level: ToastLevel
        switch (type ?? "").lowercased() {
        case "success", "ok", "done": level = .success
        case "warning", "warn": level = .warning
        case "error", "fail", "failure": level = .error
        case "progress", "loading": level = .progress
        default: level = .info
        }

        Task { @MainActor in
            AppErrorPresenter.shared.show(trimmed, level: level, duration: isLong ? 3.5 : 2.2)
        }
    }
}

enum JSOpenBridge {
    nonisolated static let notificationName = Notification.Name("JSBridgeOpen")
    nonisolated static let nameKey = "name"
    nonisolated static let urlKey = "url"
    nonisolated static let titleKey = "title"
    nonisolated static let originKey = "origin"
    nonisolated static let sourceKeyKey = "sourceKey"
    nonisolated static let presentationContextKey = "presentationContext"
    nonisolated static let deltaUpKey = "deltaUp"

    nonisolated static func post(
        name: String,
        url: String?,
        title: String?,
        origin: String?,
        sourceKey: String?,
        presentationContext: JSBrowserPresentationContext,
        deltaUp: Bool = false
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var userInfo: [String: Any] = [
            nameKey: trimmedName,
            presentationContextKey: presentationContext.rawValue,
            deltaUpKey: deltaUp
        ]
        if let url, !url.isEmpty { userInfo[urlKey] = url }
        if let title, !title.isEmpty { userInfo[titleKey] = title }
        if let origin, !origin.isEmpty { userInfo[originKey] = origin }
        if let sourceKey, !sourceKey.isEmpty { userInfo[sourceKeyKey] = sourceKey }

        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: notificationName,
                object: nil,
                userInfo: userInfo
            )
        }
    }
}

