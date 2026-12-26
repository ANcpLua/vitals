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
            let center = UNUserNotificationCenter.current()
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                    Self.log.notice("Notifications for Vitals are turned off in System Settings")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = message
                content.userInfo = [Self.targetKey: target.rawValue]
                if let sound {
                    content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.soundFile(sound)))
                }
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                Self.log.notice("Sent a banner that opens \(target.rawValue, privacy: .public)")
            } catch {
                Self.log.error("Notification failed: \(error.localizedDescription, privacy: .public)")
            }
        }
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
