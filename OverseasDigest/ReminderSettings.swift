import Combine
import Foundation
import UserNotifications

@MainActor
final class ReminderSettings: ObservableObject {
    static let requestID = "daily-digest-0800-v2"
    private static let oldRequestID = "daily-digest-0800"
    private static let defaultsKey = "dailyReminderEnabled"
    private let center = UNUserNotificationCenter.current()

    @Published var isOn: Bool
    @Published var statusMessage = "关闭时不会发出提醒。"
    @Published var nextFire: Date?
    @Published var needsSystemSettings = false

    init() {
        isOn = UserDefaults.standard.bool(forKey: Self.defaultsKey)
    }

    func sync() async {
        let settings = await center.notificationSettings()
        let pending = await center.pendingNotificationRequests()
        nextFire = nextDate(in: pending)
        let allowed = Self.isAllowed(settings.authorizationStatus)
        needsSystemSettings = isOn && settings.authorizationStatus == .denied
        if isOn && allowed && nextFire == nil {
            await schedule()
            let refreshed = await center.pendingNotificationRequests()
            nextFire = nextDate(in: refreshed)
        }
        if !isOn {
            statusMessage = "关闭时不会发出提醒。"
        } else if allowed {
            statusMessage = nextFire == nil ? "提醒尚未排定。请关闭后重新打开试试。" : "已设好。每天当地时间 8:00 提醒你查看最新简报。"
        } else if settings.authorizationStatus == .denied {
            statusMessage = "通知权限已关闭。请到系统设置里允许“猫头鹰”发送通知。"
        } else {
            statusMessage = "还没有通知权限。打开开关后，系统会询问一次。"
        }
    }

    func setOn(_ on: Bool) async {
        if !on {
            center.removePendingNotificationRequests(withIdentifiers: [Self.requestID, Self.oldRequestID])
            isOn = false
            UserDefaults.standard.set(false, forKey: Self.defaultsKey)
            nextFire = nil
            needsSystemSettings = false
            statusMessage = "每日提醒已关闭。"
            return
        }

        isOn = true
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                // 拒绝或失败时继续看系统设置，和原先吞掉错误一样。
            }
            settings = await center.notificationSettings()
        }
        guard isOn else { return }
        guard Self.isAllowed(settings.authorizationStatus) else {
            isOn = false
            UserDefaults.standard.set(false, forKey: Self.defaultsKey)
            needsSystemSettings = settings.authorizationStatus == .denied
            statusMessage = settings.authorizationStatus == .denied
                ? "通知权限已关闭。请到系统设置里允许“猫头鹰”发送通知。"
                : "没有获得通知权限，无法在早上 8:00 提醒。"
            return
        }

        await schedule()
        guard isOn else { return }
        UserDefaults.standard.set(true, forKey: Self.defaultsKey)
        needsSystemSettings = false
        let pending = await center.pendingNotificationRequests()
        nextFire = nextDate(in: pending)
        statusMessage = nextFire == nil ? "提醒尚未排定。请关闭后重新打开试试。" : "已设好。每天当地时间 8:00 提醒你查看最新简报。"
    }

    private func schedule() async {
        guard isOn else { return }
        var components = DateComponents()
        components.hour = 8
        components.minute = 0
        let content = UNMutableNotificationContent()
        content.title = "猫头鹰"
        content.body = "打开猫头鹰，查看最新简报。"
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let request = UNNotificationRequest(identifier: Self.requestID, content: content, trigger: trigger)
        do {
            try await center.add(request)
            center.removePendingNotificationRequests(withIdentifiers: [Self.oldRequestID])
            if !isOn { center.removePendingNotificationRequests(withIdentifiers: [Self.requestID]) }
        } catch {
            // 添加失败时保持静默，调用方仍会检查待发送列表。
        }
    }

    static func notifyOfUpdate(date: String) async {
        guard UserDefaults.standard.bool(forKey: defaultsKey) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard !Task.isCancelled, isAllowed(settings.authorizationStatus),
              UserDefaults.standard.bool(forKey: defaultsKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = "猫头鹰简报已更新"
        content.body = ChineseDate.string(from: date)
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: "digest-update-\(date)", content: content, trigger: nil))
    }

    private func nextDate(in requests: [UNNotificationRequest]) -> Date? {
        let match = requests.first { $0.identifier == Self.requestID }
        return (match?.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
    }

    private static func isAllowed(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }
}

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
