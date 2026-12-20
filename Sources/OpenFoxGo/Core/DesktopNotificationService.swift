import AppKit
import Foundation
import UserNotifications

/// Semantic categories for desktop alerts & click-to-focus routing.
enum DesktopAlertKind: String, Sendable {
    case gameInvite = "invite"
    case matchFound = "match"
    case yourTurn = "turn"
    case privateMessage = "pm"
    case gameFinished = "finished"
}

/// Abstract notification sink so unit tests can verify notification logic without invoking macOS `UNUserNotificationCenter`.
@MainActor
protocol DesktopNotificationDelivering: AnyObject {
    func requestAuthorizationIfNeeded()
    func deliver(kind: DesktopAlertKind, title: String, body: String, identifier: String?, userInfo: [String: String])
    func setDockBadgeCount(_ count: Int)
}

/// Bundle-safe macOS desktop notification & Dock icon badge manager.
///
/// Strictly guards `UNUserNotificationCenter.current()` behind `.app` bundle detection because
/// calling `UNUserNotificationCenter` inside an unbundled `swift test` executable raises an
/// uncatchable ObjC exception (`bundleProxyForCurrentProcess is nil`).
@MainActor
final class DesktopNotificationService: NSObject, DesktopNotificationDelivering, @preconcurrency UNUserNotificationCenterDelegate {
    static let shared = DesktopNotificationService()

    static let didActivateAlertNotification = Notification.Name("OpenFoxGo.DesktopAlertActivated")

    var isEnabled: Bool = true
    private(set) var lastBadgeCount: Int = 0
    private var didRequestAuth: Bool = false

    /// True only when running inside a real `.app` bundle with a valid bundle identifier.
    static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
        if Self.isRunningInAppBundle {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isEnabled, Self.isRunningInAppBundle, !didRequestAuth else { return }
        didRequestAuth = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func deliver(
        kind: DesktopAlertKind,
        title: String,
        body: String,
        identifier: String? = nil,
        userInfo: [String: String] = [:]
    ) {
        guard isEnabled, Self.isRunningInAppBundle else { return }
        requestAuthorizationIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        var payload: [AnyHashable: Any] = ["kind": kind.rawValue]
        for (k, v) in userInfo { payload[k] = v }
        content.userInfo = payload

        let reqID = identifier ?? "openfoxgo.\(kind.rawValue).\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: reqID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func setDockBadgeCount(_ count: Int) {
        let clamped = max(0, count)
        guard clamped != lastBadgeCount else { return }
        lastBadgeCount = clamped
        guard Self.isRunningInAppBundle, let app = NSApp else { return }
        app.dockTile.badgeLabel = clamped > 0 ? "\(clamped)" : nil
        app.dockTile.display()
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        NSApp?.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(
            name: Self.didActivateAlertNotification,
            object: nil,
            userInfo: info
        )
    }
}
