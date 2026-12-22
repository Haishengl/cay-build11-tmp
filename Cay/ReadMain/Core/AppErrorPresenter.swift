import SwiftUI
import Observation
import UIKit

enum ToastLevel {
    case success
    case info
    case warning
    case error
    case progress

    var icon: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .info:    "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error:   "xmark.circle.fill"
        case .progress: "ellipsis.circle"
        }
    }

    var tintColor: Color {
        switch self {
        case .success: .green
        case .info:    .blue
        case .warning: .orange
        case .error:   .red
        case .progress: .white
        }
    }
}

struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let level: ToastLevel
    let duration: TimeInterval
    let isProgress: Bool

    init(message: String, level: ToastLevel, duration: TimeInterval, isProgress: Bool = false) {
        self.message = Self.clean(message)
        self.level = level
        self.duration = duration
        self.isProgress = isProgress
    }

    private static func clean(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = result.last, last == "。" || last == "." {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    static func == (lhs: ToastItem, rhs: ToastItem) -> Bool {
        lhs.id == rhs.id
    }
}

@MainActor
@Observable
class AppErrorPresenter {
    static let shared = AppErrorPresenter()

    private(set) var current: ToastItem?

    private var queue: [ToastItem] = []
    private let queueLimit = 5
    private var displayTask: Task<Void, Never>?
    private var activeProgressID: UUID?

    func show(_ message: String, level: ToastLevel = .info, duration: TimeInterval = 2.0) {
        // 兜底：冷启动首帧 onAppear 可能早于 scene 就绪，这里确保窗口已装。
        CayToastWindowController.shared.install()
        let item = ToastItem(message: message, level: level, duration: duration)
        enqueue(item)
    }

    func success(_ message: String, duration: TimeInterval = 1.5) {
        show(message, level: .success, duration: duration)
    }

    func error(_ message: String, duration: TimeInterval = 3.0) {
        show(message, level: .error, duration: duration)
    }

    func warning(_ message: String, duration: TimeInterval = 2.5) {
        show(message, level: .warning, duration: duration)
    }

    func present(_ appError: AppError) {
        error(appError.localizedDescription)
    }

    func showProgress(_ message: String) -> UUID {
        CayToastWindowController.shared.install()
        let item = ToastItem(message: message, level: .progress, duration: 0, isProgress: true)
        displayTask?.cancel()
        displayTask = nil
        queue.removeAll()
        activeProgressID = item.id
        withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
            current = item
        }
        UIAccessibility.post(notification: .announcement, argument: message)
        return item.id
    }

    func completeProgress(_ id: UUID, message: String, level: ToastLevel = .success, duration: TimeInterval = 2.0) {
        guard activeProgressID == id else { return }
        activeProgressID = nil
        let item = ToastItem(message: message, level: level, duration: duration)
        withAnimation(.easeOut(duration: 0.2)) {
            current = item
        }
        UIAccessibility.post(notification: .announcement, argument: message)
        scheduleDismiss(after: duration)
    }

    func dismiss() {
        advance()
    }

    private func enqueue(_ item: ToastItem) {
        if current?.message == item.message { return }
        if queue.contains(where: { $0.message == item.message }) { return }
        if current == nil {
            present(item)
        } else {
            if queue.count >= queueLimit {
                queue.removeFirst()
            }
            queue.append(item)
        }
    }

    private func present(_ item: ToastItem) {
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) {
            current = item
        }
        UIAccessibility.post(notification: .announcement, argument: item.message)
        scheduleDismiss(after: item.duration)
    }

    private func advance() {
        displayTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            current = nil
        }
        displayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            guard !self.queue.isEmpty else {
                self.activeProgressID = nil
                return
            }
            let next = self.queue.removeFirst()
            self.present(next)
        }
    }

    private func scheduleDismiss(after seconds: TimeInterval) {
        displayTask?.cancel()
        displayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self.advance()
        }
    }
}
