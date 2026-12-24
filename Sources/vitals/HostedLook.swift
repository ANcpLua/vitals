import CoreGraphics
import Foundation
import OSLog
import VitalsCore

/// The camera for claude.ai chats: the relay's call `mac_look`. It is off until Alexander turns it on in
/// the **Hosted agents** window. Each picture is announced on the Mac first, and without a banner
/// there is none. What it asks macOS comes in through the initializer, so the checks take no picture.
@MainActor
final class HostedLook {
    static let enabledPreference = "HostedAgentsCameraEnabled"
    private nonisolated static let log = Logger(subsystem: "dev.ancplua.vitals", category: "hosted-agents")

    /// The answer for the chat: one line, and the JPEG when there is a picture.
    struct Answer: Equatable, Sendable {
        let text: String
        let jpeg: Data?
    }

    /// Read again on each use, so the switch takes effect at once.
    var enabled: Bool { defaults.bool(forKey: Self.enabledPreference) }

    private let defaults: UserDefaults
    private let mayRecord: @MainActor () -> Bool
    private let requestAccess: @MainActor () -> Void
    private let scene: @MainActor () -> LookScene
    private let announce: @MainActor (String) async -> Bool
    private let take: @Sendable (LookTarget, UInt32?) async throws -> Data

    init(
        defaults: UserDefaults = .standard,
        mayRecord: @escaping @MainActor () -> Bool = { ScreenPicture.allowed },
        requestAccess: @escaping @MainActor () -> Void = { HostedLook.askMacOS() },
        scene: @escaping @MainActor () -> LookScene = { ScreenPicture.scene() },
        announce: @escaping @MainActor (String) async -> Bool = { message in
            await AppNotifications.shared.show(title: "Picture of your screen", message: message, sound: "Tink", target: .relay)
        },
        take: @escaping @Sendable (LookTarget, UInt32?) async throws -> Data = { try await ScreenPicture.take($0, window: $1) }
    ) {
        self.defaults = defaults
        self.mayRecord = mayRecord
        self.requestAccess = requestAccess
        self.scene = scene
        self.announce = announce
        self.take = take
    }

    /// Alexander's click. Turning the camera on is also the one moment at which Vitals asks macOS for
    /// the two permissions it needs; a call from a chat never makes a prompt appear.
    func toggle() {
        let on = !enabled
        defaults.set(on, forKey: Self.enabledPreference)
        if on { requestAccess() }
    }

    /// What the window says in red while the camera is on and could not take a picture.
    var problem: String? {
        enabled && !mayRecord() ? "Vitals may not record the screen yet: System Settings, Privacy & Security, Screen & System Audio Recording." : nil
    }

    func answer(chat: String, via: String?, target: LookTarget, deadline: Date) async -> Answer {
        func refused(_ refusal: LookRefusal) -> Answer {
            Self.log.notice("No picture for cloud-\(chat, privacy: .public): \(refusal.sentence, privacy: .public)")
            return Answer(text: refusal.sentence, jpeg: nil)
        }
        if let refusal = LookRules.refusal(cameraOn: enabled, via: via, mayRecord: mayRecord) { return refused(refusal) }
        let announced = scene()
        if let refusal = LookRules.refusal(target, of: announced) { return refused(refusal) }
        guard await announce(LookRules.announcement(chat: chat, target: target, app: announced.frontApp)) else {
            return refused(.notAnnounced)
        }
        // The banner took a moment. The switch, the lock and the app in front count as they are
        // now; the window stays the one that was announced.
        if let refusal = LookRules.refusal(cameraOn: enabled, via: via, mayRecord: mayRecord)
            ?? LookRules.refusal(target, of: scene()) { return refused(refusal) }
        guard !Task.isCancelled, deadline.timeIntervalSinceNow > 0 else { return refused(.tooLate) }
        let taken = Date()
        guard let jpeg = try? await take(target, announced.frontWindow), jpeg.count <= LookRules.maxBytes else {
            return refused(.failed)
        }
        Self.log.notice("Picture for cloud-\(chat, privacy: .public): \(jpeg.count) bytes")
        return Answer(text: LookRules.caption(target: target, app: announced.frontApp, at: taken), jpeg: jpeg)
    }

    private static func askMacOS() {
        CGRequestScreenCaptureAccess()
        AppNotifications.shared.requestAuthorization()
    }
}
