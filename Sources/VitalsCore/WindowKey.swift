/// The key that opens a feature's window from any app, and closes it again: Control and Shift with one letter.
///
/// macOS moves the selection in text with these two and A, B, E, F, N or P, and Y and Z change places between an
/// English and a German keyboard, so no window has one of them. D, J, O, Q, the period and the digits are
/// Rider's on Alexander's Mac (read 2026-12-27).
/// Control+Option belongs to VoiceOver.
public struct WindowKey: Equatable, Sendable {
    /// The feature, as in `LauncherEntry.id`.
    public let feature: String
    /// The feature's name in docs/architecture.yml.
    public let name: String
    public let letter: String
    /// The letter's place on the keyboard (`kVK_ANSI_…`).
    public let code: UInt32

    init(_ feature: String, _ name: String, _ letter: String, _ code: UInt32) {
        self.feature = feature
        self.name = name
        self.letter = letter
        self.code = code
    }

    /// As it stands under the button.
    public var sign: String { "⌃⇧\(letter)" }
    /// For VoiceOver, which may leave the signs out.
    public var spoken: String { "Control Shift \(letter)" }
    /// What VoiceOver adds to the button.
    public var help: String { "\(spoken) opens and closes it from any app." }
    /// One line of `vitals hotkeys`.
    public var line: String { "\(sign)  \(spoken.padded(to: 20))  \(name)" }

    public static let all: [WindowKey] = [
        WindowKey("system", "System", "U", 32),
        WindowKey("checklists", "Progress checklists", "L", 37),
        WindowKey("board", "I have time", "I", 34),
        WindowKey("clipboard", "Clipboard", "V", 9),
        WindowKey("transcripts", "Transcripts", "T", 17),
        WindowKey("x-clips", "X Clips", "X", 7),
        WindowKey("sketch", "Sketch", "S", 1),
        WindowKey("messages", "Message agents", "M", 46),
        WindowKey("relay", "Hosted agents", "H", 4),
        WindowKey("placement", "Hotspot placement", "R", 15),
        WindowKey("keys", "API keys", "K", 40),
        WindowKey("dotfiles", "Dotfiles", "G", 5),
        WindowKey("awake", "Stay awake", "W", 13),
        WindowKey("mcp", "MCP servers", "C", 8)
    ]

    public static func of(_ feature: String) -> WindowKey? { all.first { $0.feature == feature } }
}

private extension String {
    func padded(to width: Int) -> String { self + String(repeating: " ", count: max(0, width - count)) }
}
