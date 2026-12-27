import Foundation

/// A block's colour and the one opposite to it: words stand white on the ground, and what counts stands in badges of
/// the counter colour. The colours are the app's own, because a system colour turns lighter with Increase Contrast,
/// and the same in light and dark.
public struct ChecklistShade: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public let red, green, blue: Double

        init(_ hex: Int) {
            red = Double(hex >> 16 & 0xFF) / 255
            green = Double(hex >> 8 & 0xFF) / 255
            blue = Double(hex & 0xFF) / 255
        }

        /// The contrast of WCAG 2: 4.5 is the least for small words.
        public func contrast(to other: RGB) -> Double {
            let (one, two) = (luminance, other.luminance)
            return (max(one, two) + 0.05) / (min(one, two) + 0.05)
        }

        private var luminance: Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
    }

    public static let white = RGB(0xFFFFFF)
    public let ground: RGB
    public let counter: RGB

    init(_ ground: Int, _ counter: Int) {
        self.ground = RGB(ground)
        self.counter = RGB(counter)
    }

    /// One for each number of ``ChecklistGroups``.
    public static let all = [
        ChecklistShade(0x1D5FBF, 0xFFE3B5), // blue, sand
        ChecklistShade(0x1B743A, 0xFFDFE9), // green, rose
        ChecklistShade(0x7A3DB8, 0xEDF58A), // violet, lemon
        ChecklistShade(0xA34500, 0xC4EEFF), // orange, sky
        ChecklistShade(0xB0246A, 0xC2F8CE), // magenta, mint
        ChecklistShade(0x0B6B7D, 0xFFE0CF), // teal, peach
        ChecklistShade(0x744E2C, 0xBFE2FF), // brown, sky
        ChecklistShade(0x5A6210, 0xE6DAFF), // olive, lilac
    ]
    /// Without a project.
    public static let none = ChecklistShade(0x555960, 0xFFFFFF)

    public static func of(_ number: Int?) -> ChecklistShade {
        number.flatMap { all.indices.contains($0) ? all[$0] : nil } ?? none
    }
}
