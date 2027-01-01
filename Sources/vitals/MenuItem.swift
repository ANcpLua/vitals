import AppKit
import VitalsClaude
import VitalsCore

@MainActor
extension NSMenuItem {
    func setTitle(_ title: String, color: NSColor = Palette.primary, size: CGFloat = 13) {
        self.title = title
        attributedTitle = NSAttributedString(
            string: title, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color]
        )
    }

    static func label(_ title: String, color: NSColor = Palette.secondary) -> NSMenuItem {
        let item = NSMenuItem()
        item.setTitle(title, color: color, size: 12)
        item.isEnabled = false
        return item
    }

    static func wrapping(_ view: NSView, width: CGFloat) -> NSMenuItem {
        view.frame.size.width = width
        let item = NSMenuItem()
        item.view = view
        return item
    }
}

@MainActor
enum Palette {
    static let primary = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
    static let secondary = NSColor(srgbRed: 0.61, green: 0.63, blue: 0.68, alpha: 1)
    static let track = NSColor.white.withAlphaComponent(0.10)
    static let blue = NSColor(srgbRed: 0.16, green: 0.53, blue: 1.00, alpha: 1)
    static let amber = NSColor(srgbRed: 1.00, green: 0.67, blue: 0.08, alpha: 1)
    static let mint = NSColor(srgbRed: 0.20, green: 0.82, blue: 0.62, alpha: 1)
    static let coral = NSColor(srgbRed: 1.00, green: 0.35, blue: 0.38, alpha: 1)
    /// When and by whom a checklist item was added. Violet stands for no state and for no link.
    static let history = NSColor(srgbRed: 0.77, green: 0.65, blue: 1.00, alpha: 1)

    static func usage(_ fraction: Double) -> NSColor {
        if fraction >= 0.90 { return coral }
        if fraction >= 0.70 { return amber }
        return blue
    }

    static func pressure(_ pressure: Pressure) -> NSColor {
        switch pressure {
        case .green: mint
        case .yellow: amber
        case .red: coral
        }
    }

    /// The ground of a colour on **I have time** and in the menu bar. What stands on it is black.
    static func ground(_ colour: ChecklistColour) -> NSColor {
        switch colour {
        case .red: coral
        case .yellow: amber
        case .green: mint
        }
    }

    static func processCPU(_ percent: Double) -> NSColor {
        if percent >= 100 { return coral }
        if percent >= 50 { return amber }
        return blue
    }

    /// System Settings > Accessibility > Display; read on every render.
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var differentiateWithoutColor: Bool { NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor }

    /// Secondary text, raised to primary under Increase Contrast.
    static var detail: NSColor { increaseContrast ? primary : secondary }

    /// Always paired with the state's text label.
    static func autoFix(_ state: AutoFixState) -> NSColor {
        switch state {
        case .watching: blue
        case .working: amber
        case .failing: coral
        case .ready: mint
        case .approval, .closed: secondary
        }
    }
}
