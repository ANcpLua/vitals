import AppKit
import OSLog
import UserNotifications

/// Vitals' own notifications. A banner sent through osascript belongs to Script Editor, which a
/// click on it opens; this one belongs to Vitals, and a click opens what the banner is about.
@MainActor
final class AppNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// What a click on the banner opens.
    enum Target: String {
        /// The checklist window on the items that wait for the person.
        case waiting
        /// The Vitals menu, for a reading that crossed a limit.
        case menu
        /// The Hosted agents window with the camera's switch, for a picture a chat takes.
        case relay
    }

    static let shared = AppNotifications()
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "notifications")
    private nonisolated static let targetKey = "target"

    /// Called on the main actor when the person clicks a banner.
    var onOpen: ((Target) -> Void)?
    /// True once the menu app runs in this process. The command line shares the bundle's executable
    /// but ends before a banner could be clicked, so it keeps the osascript banner.
    private(set) var active = false

    nonisolated static func target(of userInfo: [AnyHashable: Any]) -> Target {
        (userInfo[targetKey] as? String).flatMap(Target.init(rawValue:)) ?? .menu
    }

    /// The notification center needs an application bundle; the self-tests run the bare executable.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// The file macOS looks up in the sound folders, the system's included.
    static func soundFile(_ sound: String) -> String { sound + ".aiff" }

    func start() {
        guard Self.available else { return }
        UNUserNotificationCenter.current().delegate = self
        active = true
    }

    /// macOS asks the person once whether Vitals may notify. A Focus silences the banner and its sound.
    func announce(title: String, message: String, sound: String?, target: Target) {
        guard active else { return }
        Task {
            do {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                    Self.log.notice("Notifications for Vitals are turned off in System Settings")
                    return
                }
                try await add(title: title, message: message, sound: sound, target: target)
            } catch {
                Self.log.error("Notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Like `announce`, for what must not happen unannounced: true once macOS has taken a banner
    /// that it shows. It never asks for the permission, because the caller is a chat, not the person.
    func show(title: String, message: String, sound: String?, target: Target) async -> Bool {
        guard active else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard Self.showsBanners(settings.authorizationStatus, settings.alertSetting, settings.alertStyle) else { return false }
        do {
            try await add(title: title, message: message, sound: sound, target: target)
            return true
        } catch {
            Self.log.error("Notification failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Whether System Settings let a banner of Vitals appear on the screen. A Focus, which holds
    /// banners back for a while, does not show here; the banner then waits in Notification Center.
    nonisolated static func showsBanners(
        _ status: UNAuthorizationStatus, _ alert: UNNotificationSetting, _ style: UNAlertStyle
    ) -> Bool {
        status == .authorized && alert == .enabled && style != .none
    }

    /// Asks for the permission at a moment the person chose.
    func requestAuthorization() {
        guard active else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    private func add(title: String, message: String, sound: String?, target: Target) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.userInfo = [Self.targetKey: target.rawValue]
        if let sound {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.soundFile(sound)))
        }
        try await UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        Self.log.notice("Sent a banner that opens \(target.rawValue, privacy: .public)")
    }

    // Vitals has no Dock icon and may hold the key window, so show the banner in that case too.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let target = Self.target(of: response.notification.request.content.userInfo)
        await MainActor.run { AppNotifications.shared.onOpen?(target) }
    }
}
