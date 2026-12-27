import SwiftUI

/// White lilies for "I have time": decoration alone. They are drawn from curves, do not move, and are nothing to
/// VoiceOver. The stems fade out at the right, because a scroll bar can stand
/// between them and the edge.
struct BoardLilies: View {
    static let size = CGSize(width: 320, height: 170)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / Self.size.width, y: size.height / Self.size.height)
            Self.draw(in: context)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .aspectRatio(Self.size, contentMode: .fit)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private typealias Stops = [Gradient.Stop]

    private static func draw(in context: GraphicsContext) {
        glow(in: context)
        for (from, bend, to) in [((320, 150), (250, 150), (205, 92)), ((320, 150), (220, 165), (118, 104)),
                                 ((300, 150), (290, 110), (280, 62)), ((215, 148), (120, 160), (62, 118))] as [((Int, Int), (Int, Int), (Int, Int))] {
            let path = curve(point(from), point(bend), point(to))
            context.stroke(path, with: .color(tone(0x6F9A63)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
        }
        leaf(at: (262, 146), 92, turned: -62, bend: 0.12, in: context)
        leaf(at: (244, 148), 96, turned: -86, bend: -0.12, in: context)
        leaf(at: (296, 130), 74, turned: 28, bend: -0.1, in: context)
        leaf(at: (176, 143), 70, turned: -92, bend: -0.1, in: context)
        leaf(at: (290, 148), 70, turned: -20, bend: 0.1, in: context)
        bud(at: (64, 120), 46, turned: -62, in: context)
        bud(at: (280, 66), 50, turned: 8, in: context)
        bloom(at: (122, 92), 54, turned: -24, height: 0.86, in: context)
        bloom(at: (206, 74), 66, turned: 14, height: 0.9, in: context)
    }

    private static func glow(in context: GraphicsContext) {
        var context = context
        context.translateBy(x: 185, y: 86)
        context.scaleBy(x: 1, y: 86.0 / 135)
        let warm = Gradient(stops: [.init(color: tone(0xFFD9A0, 0.42), location: 0), .init(color: tone(0xFFCF97, 0.14), location: 0.55),
                                    .init(color: tone(0xFFCF97, 0), location: 1)])
        context.fill(Path(ellipseIn: CGRect(x: -135, y: -135, width: 270, height: 270)),
                     with: .radialGradient(warm, center: .zero, startRadius: 0, endRadius: 135))
    }

    private static func bloom(at place: (Int, Int), _ length: Double, turned degrees: Double, height: Double, in context: GraphicsContext) {
        var flower = placed(at: place, turned: degrees, in: context)
        flower.scaleBy(x: 1, y: height)
        let back = stops([(0, 0xC9CF8E), (0.22, 0xEFE9CF), (0.6, 0xFAF4E6), (1, 0xFFFDF7)])
        let front = stops([(0, 0xD3D795), (0.2, 0xF7F1DA), (0.55, 0xFFFAF0), (1, 0xFFFFFF)])
        for angle in [0.0, 120, 240] { petal(length, width: 0.36, turned: angle, bend: angle == 0 ? -0.03 : 0.05, back, in: flower) }
        for angle in [60.0, 180, 300] { petal(length * 0.94, width: 0.27, turned: angle, bend: 0.04, front, in: flower) }
        flower.fill(oval(.zero, length * 0.1, length * 0.1), with: .color(tone(0xB9C47C, 0.55)))

        for (index, angle) in [-62.0, -34, -10, 16, 42, 70].enumerated() {
            let reach = length * (index.isMultiple(of: 2) ? 0.46 : 0.52), turn = angle * .pi / 180
            let end = CGPoint(x: sin(turn) * reach, y: -cos(turn) * reach)
            flower.stroke(curve(.zero, CGPoint(x: end.x * 0.25, y: end.y * 0.7), end), with: .color(tone(0xDFE2AE)), lineWidth: length * 0.02)
            var tip = flower
            tip.translateBy(x: end.x, y: end.y)
            tip.rotate(by: .degrees(angle + 78))
            tip.fill(oval(.zero, length * 0.07, length * 0.024), with: .color(tone(0xD98A2B)))
            tip.fill(oval(CGPoint(x: -length * 0.012, y: -length * 0.007), length * 0.045, length * 0.009), with: .color(tone(0xF3B75C)))
        }
        flower.stroke(curve(.zero, CGPoint(x: length * 0.06, y: -length * 0.3), CGPoint(x: length * 0.03, y: -length * 0.62)),
                      with: .color(tone(0xCDD796)), style: StrokeStyle(lineWidth: length * 0.032, lineCap: .round))
        flower.fill(oval(CGPoint(x: length * 0.03, y: -length * 0.63), length * 0.036, length * 0.036), with: .color(tone(0xB6C878)))
    }

    private static func petal(_ length: Double, width: Double, turned degrees: Double, bend: Double, _ stops: Stops, in context: GraphicsContext) {
        let petal = placed(at: (0, 0), turned: degrees, in: context)
        let shape = blade(length, width: width, bend: bend)
        petal.fill(shape, with: along(length, stops))
        petal.stroke(shape, with: .color(tone(0xCDBB93, 0.75)), lineWidth: length * 0.011)
        for side in [-0.42, -0.2, 0.2, 0.42] {
            let vein = curve(CGPoint(x: side * width * 0.3 * length, y: -0.16 * length), CGPoint(x: side * width * 1.5 * length, y: -0.5 * length),
                             CGPoint(x: (side * width * 0.9 + bend * 0.6) * length, y: -0.8 * length))
            petal.stroke(vein, with: .color(tone(0xD9C9A4, 0.45)), lineWidth: length * 0.007)
        }
        let middle = curve(CGPoint(x: 0, y: -0.08 * length), CGPoint(x: bend * 0.1 * length, y: -0.5 * length),
                           CGPoint(x: bend * 0.85 * length, y: -0.92 * length))
        petal.stroke(middle, with: .color(tone(0xC5C98D, 0.8)), style: StrokeStyle(lineWidth: length * 0.018, lineCap: .round))
    }

    private static func bud(at place: (Int, Int), _ length: Double, turned degrees: Double, in context: GraphicsContext) {
        let bud = placed(at: place, turned: degrees, in: context)
        let shape = blade(length, width: 0.2, bend: 0)
        bud.fill(shape, with: along(length, stops([(0, 0xA9BD78), (0.35, 0xE6E8C6), (1, 0xFFFDF5)])))
        bud.stroke(shape, with: .color(tone(0xCDBB93, 0.75)), lineWidth: length * 0.014)
        bud.stroke(curve(.zero, CGPoint(x: -length * 0.05, y: -length * 0.5), CGPoint(x: 0, y: -length * 0.96)),
                   with: .color(tone(0xC5C98D, 0.9)), lineWidth: length * 0.02)
    }

    private static func leaf(at place: (Int, Int), _ length: Double, turned degrees: Double, bend: Double, in context: GraphicsContext) {
        let leaf = placed(at: place, turned: degrees, in: context)
        leaf.fill(blade(length, width: 0.12, bend: bend), with: along(length, stops([(0, 0x5D8A5A), (1, 0xA3C38B)])))
        leaf.stroke(curve(.zero, CGPoint(x: bend * 0.1 * length, y: -0.5 * length), CGPoint(x: bend * 0.9 * length, y: -0.95 * length)),
                    with: .color(tone(0xD5E5BD, 0.6)), lineWidth: length * 0.012)
    }

    /// A petal, bud or leaf that grows upwards from zero. Width and bend are parts of its length.
    private static func blade(_ length: Double, width: Double, bend: Double) -> Path {
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * length, y: -y * length) }
        var path = Path()
        path.move(to: .zero)
        path.addCurve(to: at(-width * 0.78 + bend * 0.4, 0.7), control1: at(-width * 0.45, 0.12), control2: at(-width * 1.05, 0.42))
        path.addCurve(to: at(bend, 1), control1: at(-width * 0.6 + bend * 0.7, 0.86), control2: at(-0.05 + bend, 0.94))
        path.addCurve(to: at(width * 0.8 + bend * 0.4, 0.67), control1: at(0.07 + bend, 0.93), control2: at(width * 0.66 + bend * 0.7, 0.84))
        path.addCurve(to: .zero, control1: at(width * 1.02, 0.4), control2: at(width * 0.45, 0.12))
        path.closeSubpath()
        return path
    }

    private static func placed(at place: (Int, Int), turned degrees: Double, in context: GraphicsContext) -> GraphicsContext {
        var context = context
        context.translateBy(x: CGFloat(place.0), y: CGFloat(place.1))
        context.rotate(by: .degrees(degrees))
        return context
    }

    private static func point(_ place: (Int, Int)) -> CGPoint { CGPoint(x: place.0, y: place.1) }

    private static func curve(_ start: CGPoint, _ control: CGPoint, _ end: CGPoint) -> Path {
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path
    }

    private static func oval(_ centre: CGPoint, _ width: Double, _ height: Double) -> Path {
        Path(ellipseIn: CGRect(x: centre.x - width, y: centre.y - height, width: width * 2, height: height * 2))
    }

    private static func along(_ length: Double, _ stops: Stops) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: 0, y: -length))
    }

    private static func stops(_ tones: [(Double, UInt32)]) -> Stops {
        tones.map { Gradient.Stop(color: tone($0.1), location: $0.0) }
    }

    private static func tone(_ hex: UInt32, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}
