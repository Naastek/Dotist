import Foundation
import UserNotifications

enum NotificationAuthStatus: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

struct ScheduledNotificationPayload: Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let body: String
    let fireDateComponents: DateComponents
    /// Optional relative fire delay (in seconds). When set, uses `UNTimeIntervalNotificationTrigger`
    /// so test/immediate reminders never miss a second boundary in `UNCalendarNotificationTrigger`.
    var fireAfterSeconds: TimeInterval? = nil
    let sound: Bool
    let categoryIdentifier: String
    let userInfo: [String: String]
}

enum NotificationActionEvent: Equatable, Sendable {
    case openTask(String)
    case completeTask(String)
    case snoozeTask(String, minutes: Int)
    case openToday
}

protocol NotificationScheduling: AnyObject {
    var onAction: (@MainActor (NotificationActionEvent) -> Void)? { get set }
    var shouldPresentSystemBanner: (@MainActor (String?) -> Bool)? { get set }

    func authorizationStatus() async -> NotificationAuthStatus
    func requestAuthorization() async -> NotificationAuthStatus
    func pendingRequestIdentifiers() async -> [String]
    func add(_ request: ScheduledNotificationPayload) async
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
    func registerCategories(completeTitle: String, snooze15Title: String, snooze60Title: String)
}

final class SystemNotificationScheduler: NSObject, NotificationScheduling, UNUserNotificationCenterDelegate {
    static let taskCategoryID = "DOTIST_TASK_REMINDER"
    static let digestCategoryID = "DOTIST_DAILY_DIGEST"
    static let completeActionID = "COMPLETE_TASK"
    static let snooze15ActionID = "SNOOZE_15M"
    static let snooze60ActionID = "SNOOZE_60M"

    var onAction: (@MainActor (NotificationActionEvent) -> Void)?
    var shouldPresentSystemBanner: (@MainActor (String?) -> Bool)?

    /// Accessing `UNUserNotificationCenter.current()` outside a proper `.app` bundle
    /// (such as `swift test` or bare CLI runs) raises an Objective-C exception.
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.bundleIdentifier != nil
            && NSClassFromString("XCTestCase") == nil
    }

    private var center: UNUserNotificationCenter? {
        Self.isAvailable ? UNUserNotificationCenter.current() : nil
    }

    override init() {
        super.init()
        center?.delegate = self
    }

    func authorizationStatus() async -> NotificationAuthStatus {
        guard let center else { return .unavailable }
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    func requestAuthorization() async -> NotificationAuthStatus {
        guard let center else { return .unavailable }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await authorizationStatus()
    }

    func pendingRequestIdentifiers() async -> [String] {
        guard let center else { return [] }
        let requests = await center.pendingNotificationRequests()
        return requests.map(\.identifier)
    }

    func add(_ request: ScheduledNotificationPayload) async {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = request.title
        if let subtitle = request.subtitle, !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        content.body = request.body
        content.sound = request.sound ? .default : nil
        content.categoryIdentifier = request.categoryIdentifier
        content.threadIdentifier = request.categoryIdentifier
        content.interruptionLevel = .timeSensitive
        content.userInfo = request.userInfo

        let trigger: UNNotificationTrigger
        if let delay = request.fireAfterSeconds {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1.0, delay), repeats: false)
        } else {
            trigger = UNCalendarNotificationTrigger(dateMatching: request.fireDateComponents, repeats: false)
        }
        let unRequest = UNNotificationRequest(identifier: request.id, content: content, trigger: trigger)
        try? await center.add(unRequest)
    }

    func removePending(identifiers: [String]) {
        guard let center, !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeDelivered(identifiers: [String]) {
        guard let center, !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func registerCategories(completeTitle: String, snooze15Title: String, snooze60Title: String) {
        guard let center else { return }
        let completeAction = UNNotificationAction(identifier: Self.completeActionID, title: completeTitle, options: [])
        let snooze15Action = UNNotificationAction(identifier: Self.snooze15ActionID, title: snooze15Title, options: [])
        let snooze60Action = UNNotificationAction(identifier: Self.snooze60ActionID, title: snooze60Title, options: [])
        let taskCategory = UNNotificationCategory(
            identifier: Self.taskCategoryID,
            actions: [completeAction, snooze15Action, snooze60Action],
            intentIdentifiers: [],
            options: []
        )
        let digestCategory = UNNotificationCategory(
            identifier: Self.digestCategoryID,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([taskCategory, digestCategory])
    }

    static func mapAction(
        actionIdentifier: String,
        categoryIdentifier: String,
        userInfo: [AnyHashable: Any]
    ) -> NotificationActionEvent? {
        if let taskID = userInfo["task_id"] as? String, !taskID.isEmpty {
            switch actionIdentifier {
            case UNNotificationDefaultActionIdentifier:
                return .openTask(taskID)
            case completeActionID:
                return .completeTask(taskID)
            case snooze15ActionID:
                return .snoozeTask(taskID, minutes: 15)
            case snooze60ActionID:
                return .snoozeTask(taskID, minutes: 60)
            default:
                return nil
            }
        }
        if categoryIdentifier == digestCategoryID && actionIdentifier == UNNotificationDefaultActionIdentifier {
            return .openToday
        }
        return nil
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let userInfo = notification.request.content.userInfo
        let isTest = (userInfo["dotist_test"] as? String) == "1"
        let taskID = userInfo["task_id"] as? String
        let hasSound = notification.request.content.sound != nil
        Task { @MainActor [weak self] in
            let shouldPresent = isTest ? true : (self?.shouldPresentSystemBanner?(taskID) ?? true)
            if !shouldPresent {
                completionHandler([])
            } else {
                completionHandler(hasSound ? [.banner, .sound, .list] : [.banner, .list])
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let content = response.notification.request.content
        let event = Self.mapAction(
            actionIdentifier: response.actionIdentifier,
            categoryIdentifier: content.categoryIdentifier,
            userInfo: content.userInfo
        )
        Task { @MainActor [weak self] in
            if let event {
                self?.onAction?(event)
            }
            completionHandler()
        }
    }
}
