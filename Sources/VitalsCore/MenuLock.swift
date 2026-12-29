import Foundation

/// The lock of the menu under the readings. Unlocked, the menu closes at the next click elsewhere, as every menu
/// does. Locked, the same rows stand in a window in its place, which stays until somebody closes it.
public struct MenuLock: Equatable, Sendable {
    public let isLocked: Bool

    public init(isLocked: Bool) {
        self.isLocked = isLocked
    }

    public var toggled: MenuLock { MenuLock(isLocked: !isLocked) }

    /// The symbol changes its shape with the state, so that colour alone never tells it.
    public var symbol: String { isLocked ? "lock.fill" : "lock.open" }

    /// The state in words, which VoiceOver says after the button's name.
    public var value: String {
        isLocked ? "locked: stays open until you close it" : "unlocked: closes when you click elsewhere"
    }

    public static let label = "Lock menu open"
    public static let help = "Locked, the menu stays open when you click elsewhere or change the app. Command-L while the menu has the keyboard."
    /// Locked, the app in front has the keyboard, so no key is named.
    public var toolTip: String {
        isLocked ? "Unlock the menu: the next click elsewhere closes it. A click on the readings closes it at once"
                 : "Lock the menu open: it stays when you click elsewhere (⌘L)"
    }

    /// What the menu bar shows is counted anew this often while the locked menu stays open. The menu itself counts
    /// when it opens.
    public static let recount: Duration = .seconds(30)
}
