import Foundation

/// The lock of a window that stays open either way. Locked, it also stays in front of the windows
/// of other applications; unlocked, a click elsewhere can cover it like any window.
public struct WindowLock: Equatable, Sendable {
    public let isLocked: Bool

    public init(isLocked: Bool) {
        self.isLocked = isLocked
    }

    public var toggled: WindowLock { WindowLock(isLocked: !isLocked) }

    /// The symbol changes its shape with the state, so that colour alone never tells it.
    public var symbol: String { isLocked ? "lock.fill" : "lock.open" }

    /// The state in words, which VoiceOver says after the button's name.
    public var value: String {
        isLocked ? "locked: stays in front of other windows until you close it"
                 : "unlocked: other windows can cover it"
    }

    public static let label = "Lock window in front"
    public static let help = "Locked, the window stays in front of other windows when you click elsewhere. Command-L."
    public static let toolTip = "Lock the window in front: it stays there when you click elsewhere (⌘L)"
}
