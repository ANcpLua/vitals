import Foundation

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
    public let keys: KeyCombination

    init(_ feature: String, _ name: String, _ letter: String, _ code: UInt32) {
        self.init(feature: feature, name: name, keys: KeyCombination([.control, .shift], letter: letter, code: code))
    }

    init(feature: String, name: String, keys: KeyCombination) {
        self.feature = feature
        self.name = name
        self.keys = keys
    }

    /// As it stands under the button.
    public var sign: String { keys.sign }
    /// What VoiceOver adds to the button.
    public var help: String { "\(keys.spoken) opens and closes it from any app." }
    /// One line of `vitals hotkeys`: the feature is what `vitals hotkeys set` takes.
    public var line: String { "\(sign)  \(keys.spoken.padded(to: 20))  \(feature.padded(to: 11))  \(name)" }

    /// What each window has until Alexander chooses another.
    public static let standard: [WindowKey] = [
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

    public static func of(_ feature: String) -> WindowKey? { standard.first { $0.feature == feature } }
}

private extension String {
    func padded(to width: Int) -> String { self + String(repeating: " ", count: max(0, width - count)) }
}

/// Modifiers with one key, by its place on the keyboard and by the letter that stood there when it was chosen.
public struct KeyCombination: Equatable, Sendable, Codable {
    public enum Modifier: String, Sendable, Codable, CaseIterable {
        // In the order in which macOS writes them.
        case control, option, shift, command

        var sign: String {
            switch self {
            case .control: "⌃"
            case .option: "⌥"
            case .shift: "⇧"
            case .command: "⌘"
            }
        }

        init?(typed: String) {
            switch typed {
            case "control", "ctrl": self = .control
            case "option", "opt", "alt": self = .option
            case "shift": self = .shift
            case "command", "cmd": self = .command
            default: return nil
            }
        }
    }

    public let modifiers: [Modifier]
    public let letter: String
    public let code: UInt32

    public init(_ modifiers: Set<Modifier>, letter: String, code: UInt32) {
        self.modifiers = Modifier.allCases.filter(modifiers.contains)
        self.letter = letter
        self.code = code
    }

    public var sign: String { modifiers.map(\.sign).joined() + letter }
    /// For VoiceOver, which may leave the signs out.
    public var spoken: String { (modifiers.map(\.rawValue.capitalized) + [letter]).joined(separator: " ") }

    /// The same keys, whatever letter was written on them.
    public func same(as other: KeyCombination) -> Bool { code == other.code && modifiers == other.modifiers }

    /// `ctrl+shift+m`, as `vitals hotkeys set` takes it. Nil when it is none. Y and Z stand in different places on an
    /// English and a German keyboard, so they are chosen in the window, where the key itself is pressed.
    public init?(typed: String) {
        var parts = typed.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.popLast()?.uppercased(), let code = Self.places[last] else { return nil }
        let modifiers = parts.compactMap(Modifier.init(typed:))
        guard modifiers.count == parts.count else { return nil }
        self.init(Set(modifiers), letter: last, code: code)
    }

    static let places: [String: UInt32] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "X": 7, "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15,
        "T": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "O": 31, "U": 32,
        "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46
    ]
}

/// The keys in force: the standard ones with what Alexander chose instead.
public struct WindowKeys: Equatable, Sendable {
    /// Only what differs from the standard.
    public private(set) var chosen: [String: KeyCombination]

    public init(chosen: [String: KeyCombination] = [:]) { self.chosen = chosen }

    public var all: [WindowKey] {
        WindowKey.standard.map { key in
            WindowKey(feature: key.feature, name: key.name, keys: chosen[key.feature] ?? key.keys)
        }
    }

    public func of(_ feature: String) -> WindowKey? { all.first { $0.feature == feature } }

    /// Gives a window other keys, or says in one sentence why not. Nil is the way back to its standard.
    /// - Parameter systemUses: Whether macOS has a shortcut of its own on these keys.
    public mutating func choose(_ keys: KeyCombination?, for feature: String,
                                systemUses: (KeyCombination) -> Bool) -> String? {
        guard let standard = WindowKey.of(feature) else { return "There is no window \(feature)." }
        let wanted = keys ?? standard.keys
        if let reason = refusal(wanted, for: feature, systemUses: systemUses) { return reason }
        chosen[feature] = wanted.same(as: standard.keys) ? nil : wanted
        return nil
    }

    private func refusal(_ keys: KeyCombination, for feature: String, systemUses: (KeyCombination) -> Bool) -> String? {
        // Option and Shift alone type characters, and one modifier is what every app uses itself, as in ⌘C.
        guard keys.modifiers.count >= 2, keys.modifiers.contains(.control) || keys.modifiers.contains(.command) else {
            return "\(keys.sign) would get in the way of typing. Take two of ⌃ ⌥ ⇧ ⌘, one of them ⌃ or ⌘, and a letter."
        }
        if let other = all.first(where: { $0.feature != feature && $0.keys.same(as: keys) }) {
            return "\(keys.sign) opens \(other.name) already."
        }
        if keys.modifiers == [.control, .option], keys.code == 4 || SketchKey.places.contains(where: { $0.code == keys.code }) {
            return "\(keys.sign) belongs to drawing on the screen."
        }
        if systemUses(keys) { return "macOS uses \(keys.sign) itself." }
        return nil
    }

    /// Keys nobody has, for whoever suggests some: first Control and Shift with a letter that neither text editing nor
    /// Rider needs, then Control, Option and Command with any letter. The caller cannot see the keys of other apps.
    public func free(systemUses: (KeyCombination) -> Bool) -> [KeyCombination] {
        let letters = KeyCombination.places.sorted { $0.key < $1.key }
        let calm = letters.filter { !"ABDEFJNOPQ0123456789".contains($0.key) }
        let candidates = calm.map { KeyCombination([.control, .shift], letter: $0.key, code: $0.value) }
            + letters.map { KeyCombination([.control, .option, .command], letter: $0.key, code: $0.value) }
        return candidates.filter { refusal($0, for: "", systemUses: systemUses) == nil }
    }

    // MARK: Kept in the app's preferences

    public init(kept: Data?) {
        self.init(chosen: kept.flatMap { try? JSONDecoder().decode([String: KeyCombination].self, from: $0) } ?? [:])
    }

    public var kept: Data? { chosen.isEmpty ? nil : try? JSONEncoder().encode(chosen) }
}

extension LauncherStatus {
    /// - Parameter refused: The windows whose keys macOS did not take.
    public static func hotkeys(_ keys: WindowKeys, refused: [String]) -> LauncherStatus {
        guard refused.isEmpty else { return LauncherStatus(.attention, "macOS refused the key of \(refused.joined(separator: ", "))") }
        let changed = keys.chosen.count
        return LauncherStatus(.neutral, "\(keys.all.count) windows have a key" + (changed > 0 ? " · \(changed) changed" : ""))
    }
}
