import AppKit
import VitalsCore

/// The most important sentence in the header of **Agents**: plain text in whole, on one or two lines.
/// It is no button and opens nothing. VoiceOver reads it as text.
@MainActor
final class SentenceLine: NSTextField {
    static let lineFont = NSFont.systemFont(ofSize: 11)
    /// Free points between the sentence and what stands left and right of it.
    static let gap: CGFloat = 12
    /// What the line under **Agents** keeps when the sentence needs the room.
    static let leastBeside: CGFloat = 100

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = Self.lineFont
        textColor = Palette.secondary
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 2
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = false
        identifier = NSUserInterfaceItemIdentifier("agents.sentence")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    var sentence: String? {
        didSet {
            stringValue = sentence ?? ""
            isHidden = sentence == nil
        }
    }

    private func height(in width: CGFloat) -> CGFloat {
        ceil(attributedStringValue.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    private var oneLine: NSSize {
        let size = attributedStringValue.size()
        // A label draws two points inside its frame on each side.
        return NSSize(width: ceil(size.width) + 5, height: ceil(size.height))
    }

    /// The narrowest frame that holds the sentence on two lines.
    var twoLineWidth: CGFloat {
        let one = oneLine
        var width = ceil(one.width / 2)
        while width < one.width, height(in: width - 4) > one.height * 2 { width += 4 }
        return width
    }

    /// True when the frame shows every word.
    var showsAll: Bool { height(in: frame.width - 4) <= frame.height + 0.5 }

    /// Places the sentence against the buttons on its right, in the band of the header, and returns where it begins.
    /// It takes one line when the room allows it and two when not, and then the room it needs, so it is never cut.
    func place(from left: CGFloat, to right: CGFloat, bottom: CGFloat, height band: CGFloat) -> CGFloat {
        guard !isHidden else { return right }
        let one = oneLine
        let width = one.width <= right - left ? one.width : max(twoLineWidth, min(right - left, one.width))
        let lines: CGFloat = one.width <= width ? 1 : 2
        let height = one.height * lines
        frame = NSRect(x: right - width, y: bottom + floor((band - height) / 2), width: width, height: height)
        return frame.minX
    }
}
