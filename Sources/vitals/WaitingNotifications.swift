import AppKit
import OSLog
import UserNotifications

/// Vitals' own notifications for new checklist items. A banner sent through osascript belongs to
/// Script Editor, which a click on it opens; this one belongs to Vitals and opens the checklist window.
@MainActor
final class WaitingNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WaitingNotifications()
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "notifications")

    /// Called on the main actor when the person clicks a banner.
    var onOpen: (() -> Void)?

    /// The notification center needs an application bundle; the self-tests run the bare executable.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// The file macOS looks up in the sound folders, the system's included.
    static func soundFile(_ sound: String) -> String { sound + ".aiff" }

    func start() {
        guard Self.available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// macOS asks the person once whether Vitals may notify. A Focus silences the banner and its sound.
    func announce(title: String, message: String, sound: String?) {
        guard Self.available else { return }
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
                if let sound {
                    content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.soundFile(sound)))
                }
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                Self.log.notice("Announced a checklist item that waits for the person")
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
        await MainActor.run { WaitingNotifications.shared.onOpen?() }
    }
}
