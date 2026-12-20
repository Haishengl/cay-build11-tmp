import UIKit

enum ReaderWidgetRefreshEvent: Equatable {
    case clock, battery, all

    func includes(_ widget: LayoutWidget) -> Bool {
        switch self {
        case .all: widget.item.isDynamic
        case .battery: widget.item.isBatteryDriven
        case .clock: widget.refreshCadence != nil
        }
    }
}

enum ReaderWidgetRefreshCadence: Int, Comparable {
    case second, minute, hour, day

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    func nextFireDate(after date: Date, calendar: Calendar = .current) -> Date? {
        let component: Calendar.Component = switch self {
        case .second: .second
        case .minute: .minute
        case .hour: .hour
        case .day: .day
        }
        return calendar.dateInterval(of: component, for: date)?.end
    }

    var tolerance: TimeInterval {
        switch self {
        case .second: 0.05
        case .minute: 1
        case .hour, .day: 5
        }
    }
}

extension ReaderDisplayItem {
    var isBatteryDriven: Bool {
        switch self {
        case .batteryLevel, .batteryIcon, .batteryIconWithNumber, .batteryBar: true
        default: false
        }
    }
}

extension LayoutWidget {
    var refreshCadence: ReaderWidgetRefreshCadence? {
        switch item {
        case .currentTimeWithSeconds: .second
        case .currentTime, .readingDuration, .remainingTime: .minute
        case .currentDate, .weekday: .day
        case .customDateFormat: Self.dateCadence(for: customDateFormat ?? "yyyy/MM/dd HH:mm")
        default: nil
        }
    }

    private static func dateCadence(for format: String) -> ReaderWidgetRefreshCadence? {
        // ICU date fields inside apostrophes are literals, including escaped ''.
        var quoted = false
        var fields = Set<Character>()
        for character in format {
            if character == "'" { quoted.toggle() }
            else if !quoted { fields.insert(character) }
        }
        if !fields.isDisjoint(with: Set("sSA")) { return .second }
        if fields.contains("m") { return .minute }
        if !fields.isDisjoint(with: Set("hHKkjJCabBvzZOXVx")) { return .hour }
        if !fields.isDisjoint(with: Set("GyYuUrQqMLlwWdDFgEec")) { return .day }
        return nil
    }
}

/// One visible page owns one demand-driven clock. Cached pages subscribe to nothing.
/// Injected time/activity/notification sources let tests exercise hours without sleeping.
@MainActor
final class ReaderWidgetRefreshDriver {
    private let notifications: NotificationCenter
    private let now: () -> Date
    private let applicationIsActive: () -> Bool
    private let refresh: (ReaderWidgetRefreshEvent) -> Void
    private var observers: [NSObjectProtocol] = []
    private var cadence: ReaderWidgetRefreshCadence?
    private var observesBattery = false
    private var visible = false
    private var active = false
    private(set) var timer: Timer?

    init(
        notifications: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init,
        applicationIsActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
        refresh: @escaping (ReaderWidgetRefreshEvent) -> Void
    ) {
        self.notifications = notifications
        self.now = now
        self.applicationIsActive = applicationIsActive
        self.refresh = refresh
    }

    func configure(widgets: [LayoutWidget], isFirstPage: Bool, enabled: Bool) {
        let visibleWidgets = enabled ? widgets.filter { $0.pageScope.shouldShow(isFirstPage: isFirstPage) } : []
        let newCadence = visibleWidgets.compactMap(\.refreshCadence).min()
        let newBattery = visibleWidgets.contains { $0.item.isBatteryDriven }
        guard cadence != newCadence || observesBattery != newBattery else { return }
        cadence = newCadence
        observesBattery = newBattery
        synchronizeSubscriptions()
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        synchronizeSubscriptions()
        if visible, active { refresh(.all) }
    }

    private func synchronizeSubscriptions() {
        timer?.invalidate()
        timer = nil
        observers.forEach(notifications.removeObserver)
        observers.removeAll()
        active = visible && applicationIsActive()
        guard visible, cadence != nil || observesBattery else { return }

        observe(UIApplication.willResignActiveNotification) { driver in
            driver.active = false
            driver.timer?.invalidate()
            driver.timer = nil
        }
        observe(UIApplication.didBecomeActiveNotification) { driver in
            driver.active = true
            driver.refresh(.all)
            driver.scheduleClock()
        }
        if cadence != nil {
            observe(UIApplication.significantTimeChangeNotification) { driver in
                guard driver.active else { return }
                driver.refresh(.clock)
                driver.scheduleClock()
            }
        }
        if observesBattery {
            for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
                observe(name) { driver in
                    guard driver.active else { return }
                    driver.refresh(.battery)
                }
            }
        }
        scheduleClock()
    }

    private func observe(_ name: Notification.Name, handler: @escaping @MainActor @Sendable (ReaderWidgetRefreshDriver) -> Void) {
        observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        })
    }

    private func scheduleClock() {
        timer?.invalidate()
        timer = nil
        guard visible, active, let cadence,
              let fireDate = cadence.nextFireDate(after: now()) else { return }
        let scheduled = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.visible, self.active else { return }
                self.refresh(.clock)
                self.scheduleClock()
            }
        }
        scheduled.tolerance = cadence.tolerance
        timer = scheduled
        // Clock labels need not interrupt a tracking gesture.
        RunLoop.main.add(scheduled, forMode: .default)
    }

    isolated deinit {
        timer?.invalidate()
        observers.forEach(notifications.removeObserver)
    }
}
