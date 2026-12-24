import CoreGraphics
import Foundation

/// What a claude.ai chat that Alexander asked to look may see of the screen: the relay's tool
/// `mac_look` (2026-12-24). The rules are here, without AppKit, so that they run on sample data.
public enum LookTarget: Equatable, Sendable {
    case frontWindow
    case allDisplays
}

/// The screen as it is before a picture: nothing that is on it, only what the rules ask.
public struct LookScene: Equatable, Sendable {
    public var locked: Bool
    public var frontApp: String?
    public var frontBundleID: String?
    /// The window of the front app that lies on top, by its number in the window server.
    public var frontWindow: UInt32?

    public init(locked: Bool, frontApp: String?, frontBundleID: String?, frontWindow: UInt32?) {
        self.locked = locked
        self.frontApp = frontApp
        self.frontBundleID = frontBundleID
        self.frontWindow = frontWindow
    }
}

/// Why there is no picture. The chat gets the sentence as an ordinary answer.
public enum LookRefusal: Equatable, Sendable {
    case cameraOff
    case platform
    case noPermission
    case locked
    case passwordManager(String)
    case noWindow
    case notAnnounced
    case tooLate
    case failed

    public var sentence: String {
        switch self {
        case .cameraOff:
            "Alexander has the camera off, so there is no picture; the switch is in Vitals on the Mac, under Hosted agents (the RELAY pill)."
        case .platform:
            "Only a claude.ai chat can look at Alexander's screen, so Vitals took no picture."
        case .noPermission:
            "macOS does not let Vitals record the screen, so there is no picture; Alexander can allow it in System Settings, Privacy & Security, Screen & System Audio Recording."
        case .locked:
            "The Mac's screen is locked, so there is no picture."
        case .passwordManager(let name):
            "\(name) is in front on the Mac, and Vitals takes no picture while a password manager is."
        case .noWindow:
            "No window is in front on the Mac, so there is no picture; all_displays shows the whole screen."
        case .notAnnounced:
            "Vitals could not announce a picture on the Mac, so it took none; Alexander can allow its banners in System Settings, Notifications, Vitals."
        case .tooLate:
            "The time for this call ran out before the picture, so Vitals took none."
        case .failed:
            "macOS gave Vitals no picture this time."
        }
    }
}

public enum LookRules {
    /// The one platform that may look, as the relay reads it from the chat's sign-in.
    public static let platform = "claude.ai"
    /// The longest side of a picture, in pixels.
    public static let longestSide = 1_600
    /// The most a JPEG may weigh: 140,000 characters of base64. claude.ai takes a tool result of
    /// about 150,000 characters (claude.com/docs/connectors/building, read 2026-12-24) and does not
    /// say that a picture counts less than text. The relay refuses more (`LOOK_MAX_BASE64`), and
    /// the link itself would take 32 MiB.
    public static let maxBytes = 105_000

    /// 1Password 8 is com.1password.1password, 7 and earlier com.agilebits.*; the other three have one ID.
    private static let passwordManagers = [
        "com.apple.passwords", "com.apple.keychainaccess", "com.1password.", "com.agilebits.", "com.bitwarden.",
    ]

    public static func isPasswordManager(_ bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.lowercased() else { return false }
        return passwordManagers.contains { bundleID == $0 || ($0.hasSuffix(".") && bundleID.hasPrefix($0)) }
    }

    /// What stands against a picture before anything is read from the screen.
    public static func refusal(cameraOn: Bool, via: String?, mayRecord: () -> Bool) -> LookRefusal? {
        if via != platform { return .platform }
        if !cameraOn { return .cameraOff }
        return mayRecord() ? nil : .noPermission
    }

    /// What on the screen stands against a picture.
    public static func refusal(_ target: LookTarget, of scene: LookScene) -> LookRefusal? {
        if scene.locked { return .locked }
        if isPasswordManager(scene.frontBundleID) { return .passwordManager(scene.frontApp ?? "A password manager") }
        return target == .frontWindow && scene.frontWindow == nil ? .noWindow : nil
    }

    /// Whether the session's dictionary says that somebody could be looking at an open screen. No
    /// dictionary, a missing console and a locked screen all count as locked.
    public static func isLocked(session: [String: Any]?) -> Bool {
        guard let session, (session["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue == true else { return true }
        // An unlocked session has no such key (macOS 27.3, 2026-12-24).
        guard let locked = session["CGSSessionScreenIsLocked"] else { return false }
        return (locked as? NSNumber)?.boolValue ?? true
    }

    /// The top window of an app in the window server's list, which runs from front to back. Layer 0
    /// leaves out menus, the Dock and banners; tiny and see-through windows are helpers nobody sees.
    public static func frontWindow(of pid: Int32, in windows: [[String: Any]]) -> UInt32? {
        windows.first { window in
            let bounds = window[kCGWindowBounds as String] as? [String: Any]
            func side(_ key: String) -> Double { (bounds?[key] as? NSNumber)?.doubleValue ?? 0 }
            return (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                && (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
                && (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.05
                && side("Width") >= 40 && side("Height") >= 40
        }.flatMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    }

    /// Where each picture goes on one canvas whose longest side stays within `longest`. Several
    /// displays stand in a row or in a column, whichever leaves them larger: two wide ones side by
    /// side would each get half the width. Nothing is enlarged.
    public static func layout(_ sizes: [CGSize], longest: CGFloat = CGFloat(longestSide)) -> (canvas: CGSize, places: [CGRect]) {
        func arranged(inRow: Bool) -> (canvas: CGSize, places: [CGRect]) {
            let along = sizes.map { inRow ? $0.width : $0.height }.reduce(0, +)
            let across = sizes.map { inRow ? $0.height : $0.width }.max() ?? 0
            let scale = min(1, longest / max(along, across, 1))
            var offset: CGFloat = 0
            let places = sizes.map { size in
                let place = CGRect(x: inRow ? offset : 0, y: inRow ? 0 : offset,
                                   width: size.width * scale, height: size.height * scale)
                offset += (inRow ? size.width : size.height) * scale
                return place
            }
            let canvas = inRow ? CGSize(width: along * scale, height: across * scale)
                : CGSize(width: across * scale, height: along * scale)
            return (CGSize(width: max(1, canvas.width.rounded(.down)), height: max(1, canvas.height.rounded(.down))), places)
        }
        let row = arranged(inRow: true), column = arranged(inRow: false)
        return (row.places.first?.width ?? 0) >= (column.places.first?.width ?? 0) ? row : column
    }

    /// The banner's text, said before the picture is taken.
    public static func announcement(chat: String, target: LookTarget, app: String?) -> String {
        "@cloud-\(chat) (\(platform)) takes a picture of " + subject(target, app: app)
    }

    /// The one line beside the picture: of what, and when.
    public static func caption(target: LookTarget, app: String?, at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH:mm:ss 'UTC'xxx"
        return "Alexander's Mac, \(subject(target, app: app)), taken \(formatter.string(from: date))."
    }

    private static func subject(_ target: LookTarget, app: String?) -> String {
        switch target {
        case .frontWindow: "the window in front" + (app.map { " (\(line($0)))" } ?? "")
        case .allDisplays: "all displays"
        }
    }

    /// An app names itself; its name stays one short line in the banner and beside the picture.
    private static func line(_ name: String) -> String {
        String(name.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(80))
    }
}
