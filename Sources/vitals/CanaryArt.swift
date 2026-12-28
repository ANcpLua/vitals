import AppKit
import VitalsCore

/// The drawings of the Canaries window, as paths in points of the design, y downwards. Nothing here moves.
/// A path is written as in an SVG file, which keeps a curve on one line.
@MainActor
struct CanaryArt {
    let context: CGContext

    static let ink = NSColor(srgbRed: 0.09, green: 0.23, blue: 0.29, alpha: 1)
    static let sun = color(0xffd23f)

    static func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    /// Draws into a view that counts upwards: `size` of the design fills `bounds`.
    static func draw(in bounds: NSRect, design size: NSSize, _ body: (CanaryArt) -> Void) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: bounds.minX, y: bounds.maxY)
        context.scaleBy(x: bounds.width / size.width, y: -bounds.height / size.height)
        body(CanaryArt(context: context))
        context.restoreGState()
    }

    static func image(design size: NSSize, scale: CGFloat, _ body: (CanaryArt) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        body(CanaryArt(context: context))
        return context.makeImage()
    }

    // MARK: Strokes and fills

    private func fill(_ path: String, _ hex: Int, _ alpha: CGFloat = 1) {
        context.addPath(SVGPath.path(path))
        context.setFillColor(Self.color(hex, alpha).cgColor)
        context.fillPath()
    }

    private func line(_ path: String, _ hex: Int, _ width: CGFloat) {
        context.addPath(SVGPath.path(path))
        context.setStrokeColor(Self.color(hex).cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.strokePath()
    }

    private func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ hex: Int, _ alpha: CGFloat = 1) {
        context.setFillColor(Self.color(hex, alpha).cgColor)
        context.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }

    private func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int, _ alpha: CGFloat = 1) { oval(x, y, radius, radius, hex, alpha) }

    /// Draws at another place, turned and scaled. `flipped` looks to the left.
    private func at(_ x: CGFloat, _ y: CGFloat, turned degrees: CGFloat = 0, _ scale: CGFloat = 1, tall: CGFloat = 1, flipped: Bool = false,
                    _ body: () -> Void) {
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.rotate(by: degrees * .pi / 180)
        context.scaleBy(x: flipped ? -scale : scale, y: scale * tall)
        body()
        context.restoreGState()
    }

    private func gradient(_ top: Int, _ bottom: Int, from: CGFloat, to: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: [Self.color(top).cgColor, Self.color(bottom).cgColor] as CFArray, locations: nil) else { return }
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: .drawsAfterEndLocation)
    }

    // MARK: Birds

    private struct Feathers {
        let body, shade, light, wing, tail: Int
    }

    private static func feathers(_ plumage: Canary.Plumage) -> Feathers {
        switch plumage {
        case .lemon: Feathers(body: 0xffd91f, shade: 0xf5b400, light: 0xfff08a, wing: 0xf9c30f, tail: 0xdd9500)
        case .orange: Feathers(body: 0xff8a3c, shade: 0xec6420, light: 0xffc08a, wing: 0xf77427, tail: 0xc94c12)
        case .white: Feathers(body: 0xfffdf4, shade: 0xe3dfd0, light: 0xffffff, wing: 0xf3efe0, tail: 0xc5beaa)
        case .pied: Feathers(body: 0xffdf3a, shade: 0xf0b60c, light: 0xfff3a0, wing: 0x8a8a4a, tail: 0x5b5c2e)
        case .crested: Feathers(body: 0xffe873, shade: 0xefc437, light: 0xfff8c4, wing: 0xfbd84c, tail: 0xd3a01e)
        }
    }

    enum Pose { case sitting, singing, scolding, flying, bathing, sleeping }

    static let birdSize = NSSize(width: 200, height: 205)
    private static let outline = "M154 58C151 34 131 23 111 27C91 31 84 47 77 65C63 84 46 104 41 131C37 151 43 162 56 168C82 179 119 174 139 149C156 126 153 104 153 86C157 77 157 68 154 58Z"

    /// One bird in `birdSize`. It looks to the right and stands at y 190.
    func bird(_ plumage: Canary.Plumage, _ pose: Pose = .sitting) {
        let color = Self.feathers(plumage)
        if pose != .flying, pose != .bathing {
            line("M94 166v22m-9 2q9-7 20 0M116 164v24m-9 2q9-7 20 0", 0xd9796a, 5)
        }
        if pose == .flying { fill("M112 92C122 58 146 26 184 12C186 52 166 92 130 118Z", color.shade) }
        fill("M46 134C36 158 22 178 6 196Q18 201 28 194Q36 200 44 188C54 180 66 170 76 160Z", color.tail)
        fill("M50 140C42 160 30 178 18 193Q28 192 34 186C46 176 58 166 68 158Z", color.wing)
        if pose == .scolding {
            fill("M116 28C104 20 98 8 100-4C108 0 114 6 117 13C117 2 122-8 131-14C134-4 134 6 131 14C137 8 144 5 152 5C150 16 143 25 134 29Z", color.shade)
        }
        fill(Self.outline, color.body)
        context.saveGState()
        context.addPath(SVGPath.path(Self.outline))
        context.clip()
        fill("M30 150C80 172 128 150 160 92L170 200H20Z", color.shade, 0.75)
        fill("M84 60C92 38 112 30 134 36C118 38 100 48 92 70Z", color.light)
        oval(136, 112, 13, 22, color.light, 0.7)
        if plumage == .pied { fill("M84 20h44C126 40 108 50 82 58Z", 0x8a8a4a) }
        context.restoreGState()
        if pose == .flying {
            fill("M106 104C98 58 66 20 22 4C18 30 24 44 32 54Q24 56 38 74Q32 78 50 94Q48 100 66 112C82 124 104 124 106 104Z", color.wing)
            line("M38 26C62 46 80 72 90 100M40 56C56 70 68 84 76 104", color.tail, 4)
        } else {
            fill("M80 88C108 80 126 102 116 126C106 148 74 158 34 170C40 160 38 156 42 148C40 142 48 136 48 128C52 112 62 94 80 88Z", color.wing)
            line("M58 150C78 146 96 138 105 122M62 132C76 130 88 124 95 112", color.tail, 4)
            line("M80 90C96 87 108 94 113 105", color.light, 4)
        }
        if pose == .singing || pose == .scolding {
            // The one that scolds stands on a coral ground.
            let scolds = pose == .scolding
            fill("M151 50Q168 44 179 49Q168 60 153 63Z", scolds ? 0xffc24a : 0xff9d7e)
            fill("M153 64Q164 68 171 80Q158 81 151 74Z", scolds ? 0xb8431f : 0xe4775c)
        } else {
            fill("M152 52Q168 54 176 65Q164 72 152 74Z", 0xff9d7e)
            fill("M153 64Q166 66 176 65Q164 72 152 74Z", 0xe4775c)
        }
        if pose == .scolding { dot(122, 74, 11, 0xff4b33, 0.8) } else { dot(123, 73, 8, 0xff8f6b, 0.55) }
        if pose == .sleeping {
            line("M125 57q8 7 15 0", 0x2b2320, 4)
        } else {
            dot(134, 54, 7.5, 0x2b2320)
            dot(136.5, 51, 2.7, 0xffffff)
            dot(132, 57, 1.3, 0xffffff)
            if pose == .scolding { line("M116 38L147 49", 0x2b2320, 7) }
        }
        if plumage == .crested {
            fill("M90 42C84 24 100 8 122 10C146 10 158 28 153 42Q146 34 141 43Q134 33 127 42Q119 33 112 43Q102 35 90 42Z", 0xa5793a)
            line("M102 27Q118 14 138 22", 0xc99a55, 4)
        }
    }

    static let noteSize = NSSize(width: 34, height: 42)

    func note() {
        at(12, 33) {
            line("M6 0V-28Q18-26 18-14", 0x173a4a, 5)
            at(0, 0, turned: -20) { oval(0, 0, 9, 7, 0x173a4a) }
        }
    }

    // MARK: Things around them

    private func blossom(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat = 1, turned: CGFloat = 0) {
        at(x, y, turned: turned, scale) {
            for angle in stride(from: 0, to: 360, by: 72) {
                at(0, 0, turned: CGFloat(angle)) { oval(0, -13, 9.5, 13, angle % 144 == 0 ? 0xffd7e4 : 0xffc2d6) }
            }
            dot(0, 0, 6, 0xf2577f)
            dot(0, 0, 2.5, 0xffe27a)
        }
    }

    private func leaf(_ x: CGFloat, _ y: CGFloat, turned: CGFloat, _ scale: CGFloat = 1) {
        at(x, y, turned: turned, scale) {
            fill("M0 0C10-20 40-22 58 0C40 16 14 16 0 0Z", 0x3f9f58)
            fill("M0 0C10-20 40-22 58 0Z", 0x62bf6b)
        }
    }

    private func cloud(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) {
        at(x, y, scale) {
            fill("M0 60a30 30 0 0 1 16-56a44 44 0 0 1 82-12a36 36 0 0 1 54 26a22 22 0 0 1 4 42Z", 0xffffff)
            fill("M0 60a30 30 0 0 1-14-26c30 16 120 14 186 6a22 22 0 0 1-16 20Z", 0xd8f0f6)
        }
    }

    private func heart(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat, _ hex: Int) {
        at(x, y, scale) { fill("M0 8C-6-4-24-2-20 14C-17 25-6 32 0 38C6 32 17 25 20 14C24-2 6-4 0 8Z", hex) }
    }

    private func drop(_ x: CGFloat, _ y: CGFloat, turned: CGFloat, _ scale: CGFloat = 1) {
        at(x, y, turned: turned, scale) { fill("M0-14C8-2 9 3 9 7a9 9 0 0 1-18 0C-9 3-8-2 0-14Z", 0xe9fbff) }
    }

    private func twig(_ y: Int) {
        fill("M-10 \(y + 4)Q150 \(y - 8) 310 \(y + 2)V\(y + 20)Q150 \(y + 12) -10 \(y + 20)Z", 0x8a5a3a)
        fill("M-10 \(y + 14)Q150 \(y + 4) 310 \(y + 13)V\(y + 20)Q150 \(y + 12) -10 \(y + 20)Z", 0x683f27)
    }

    private func chick(_ x: CGFloat, _ y: CGFloat) {
        at(x, y, 0.9) {
            oval(0, 30, 27, 32, 0xffe35a)
            fill("M-27 34a27 32 0 0 0 54 0q-27 18-54 0Z", 0xf5bd1c)
            line("M-4-2q-4-12-10-13M1-2q1-12 6-16", 0xf5bd1c, 4)
            fill("M-13 24Q0-2 13 24Q0 30-13 24Z", 0xff9d7e)
            fill("M-13 24Q0 46 13 24Q0 30-13 24Z", 0xe4775c)
            dot(-16, 15, 4, 0x2b2320)
            dot(16, 15, 4, 0x2b2320)
        }
    }

    // MARK: The sky with the branch

    static let skyHeight: CGFloat = 540
    /// Where the birds' feet are.
    static let branch: CGFloat = 400

    func sky() {
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: 1_200, height: Self.skyHeight))
        gradient(0x52bfe8, 0xd3f1ee, from: 0, to: Self.skyHeight * 0.75)
        dot(1_010, 112, 190, 0xffffff, 0.16)
        dot(1_010, 112, 135, 0xfff6c0, 0.4)
        context.saveGState()
        context.addEllipse(in: CGRect(x: 922, y: 24, width: 176, height: 176))
        context.clip()
        gradient(0xfff3a6, 0xffcf3a, from: 24, to: 200)
        context.restoreGState()
        cloud(700, 120, 0.7)
        cloud(1_050, 176, 0.75)
        cloud(-20, 250, 0.6)
        fill("M0 330C160 240 330 280 480 320C680 240 900 220 1200 310V540H0Z", 0xa5dcb4)
        fill("M0 410C240 310 460 360 640 400C840 320 1040 330 1200 380V540H0Z", 0x74c887)
        fill("M0 465C300 400 700 480 1200 435V540H0Z", 0x4bae67)
        for index in 0..<26 {
            dot(CGFloat(20 + index * 47), CGFloat(502 + index * 37 % 30), CGFloat(4 + index % 3), [0xffffff, 0xffe05a, 0xff9fbe][index % 3])
        }
        fill("M-400 416C230 394 860 414 1700 400L1700 426C860 434 230 416 -400 424Z", 0x8a5a3a)
        fill("M-400 422C230 410 860 428 1700 418L1700 426C860 434 230 416 -400 424Z", 0x683f27)
        for index in 0..<14 {
            let x = -400 + (CGFloat(index) + 0.5) * 150, y = Self.branch
            leaf(x, y + 20, turned: index % 2 == 1 ? 24 : 140, 0.9)
            blossom(x + 22, y + 30 + CGFloat(index % 3) * 9, 1.05, turned: CGFloat(index) * 31)
            if index % 2 == 1 { blossom(x - 20, y + 40, 0.8, turned: CGFloat(index) * 50) }
        }
        context.restoreGState()
    }

    // MARK: The six pictures

    static let pictureSize = NSSize(width: 300, height: 300)

    func picture(_ scene: CanaryPicture.Scene) {
        func ground(_ hex: Int) {
            context.setFillColor(Self.color(hex).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        switch scene {
        case .bath:
            ground(0xff9480)
            dot(150, 140, 112, 0xffb3a1)
            oval(150, 270, 122, 13, 0xe2705d)
            at(62, 44, 0.98) { bird(.lemon, .bathing) }
            fill("M38 178Q150 160 262 178Q256 262 190 266H110Q44 262 38 178Z", 0x2f8fc4)
            fill("M190 266Q256 262 262 178Q240 174 222 172Q222 240 160 266Z", 0x2273a4)
            fill("M38 178Q150 160 262 178Q150 206 38 178Z", 0xbdeefa)
            line("M80 178q18 8 36 0M170 180q20 8 40 0", 0xffffff, 4)
            for (x, y, turned, scale) in [(46, 130, -30, 1), (70, 92, -20, 0.8), (258, 128, 30, 1), (236, 72, 20, 0.8),
                                          (30, 86, -34, 0.6), (276, 84, 32, 0.6)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
                drop(x, y, turned: turned, scale)
            }
        case .flight:
            ground(0x4dbbe6)
            dot(252, 44, 66, 0x8fd8ef)
            dot(252, 44, 40, 0xffe36b)
            cloud(10, 214, 0.85)
            cloud(196, 190, 0.6)
            cloud(28, 56, 0.42)
            at(150, 150, turned: -14) { at(-106, -104, 1.05) { bird(.orange, .flying) } }
        case .seeds:
            ground(0xa9dc8f)
            dot(150, 150, 125, 0xc6eab0)
            line("M196 210Q202 260 194 310", 0x3f9f58, 13)
            leaf(196, 276, turned: -150, 1.2)
            leaf(198, 268, turned: -25, 1.2)
            at(196, 206, tall: 0.72) {
                for index in 0..<18 { at(0, 0, turned: CGFloat(index) * 20) { oval(0, -62, 13, 30, index % 2 == 1 ? 0xffc21a : 0xff9f1c) } }
                dot(0, 0, 50, 0x6b4226)
                dot(0, 0, 36, 0x4d2d18)
                for index in 0..<14 {
                    let turn = Double(index) * 2.4, far = Double(index).squareRoot() * 11
                    dot(cos(turn) * far, sin(turn) * far, 3.5, 0xc08a4e)
                }
            }
            at(74, 18, 0.98) { bird(.pied) }
            fill("M247 74q10-8 16 2q-8 10-16-2Z", 0x3a2a20)
            line("M250 75q6-3 10 1", 0xffffff, 2)
        case .cuddle:
            ground(0xff8fb0)
            dot(150, 140, 118, 0xffb0c8)
            twig(234)
            at(-14, 66, 0.94) { bird(.crested) }
            at(314, 66, 0.94, flipped: true) { bird(.white) }
            heart(150, 30, 1.15, 0xe8315f)
            heart(112, 22, 0.5, 0xffffff)
            heart(192, 14, 0.6, 0xffffff)
            blossom(40, 254)
            blossom(262, 252, 1.1, turned: 30)
            blossom(150, 250, 0.8, turned: 12)
        case .nest:
            ground(0x35b3a4)
            dot(150, 130, 118, 0x66cbbd)
            chick(84, 136)
            chick(150, 130)
            chick(216, 136)
            fill("M28 188Q150 168 272 188Q262 276 150 278Q38 276 28 188Z", 0xb27a45)
            fill("M272 188Q262 276 150 278Q110 278 82 266Q220 262 244 184Z", 0x8f5c30)
            line("M24 196Q90 176 150 200T276 190M36 222Q100 204 160 228T264 216M60 250Q120 234 170 254T238 244M50 184Q110 214 170 188T262 204", 0xdba665, 6)
            leaf(24, 212, turned: 160, 0.7)
            leaf(268, 204, turned: 10, 0.7)
        case .sleep:
            ground(0x3b4a9c)
            dot(226, 66, 54, 0x5564b5)
            dot(226, 66, 34, 0xfff0b0)
            dot(214, 58, 6, 0xf3d984)
            dot(236, 78, 8, 0xf3d984)
            for (x, y, radius) in [(40, 40, 3), (92, 24, 2.5), (140, 52, 3), (30, 120, 2.5), (276, 150, 3), (250, 190, 2),
                                   (170, 20, 2)] as [(CGFloat, CGFloat, CGFloat)] { dot(x, y, radius, 0xffffff) }
            twig(240)
            at(40, 56, 1.02) { bird(.lemon, .sleeping) }
            leaf(250, 250, turned: 20, 0.9)
            leaf(40, 254, turned: 150, 0.8)
        }
    }
}

/// Reads the path letters that the drawings above use: M L H V C Q T A Z, small ones relative.
enum SVGPath {
    static func path(_ text: String) -> CGPath {
        let path = CGMutablePath()
        let scanner = Scanner(string: text)
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " ,")
        let letters = CharacterSet.letters
        var point = CGPoint.zero, begin = CGPoint.zero, control = CGPoint.zero
        var letter: Character = "M"

        func number() -> CGFloat { CGFloat(scanner.scanDouble() ?? 0) }
        while !scanner.isAtEnd {
            let before = scanner.currentIndex
            if let next = scanner.scanCharacter(), next.unicodeScalars.allSatisfy(letters.contains) {
                letter = next
            } else {
                // Numbers without a letter repeat the last one, and after a move they draw lines.
                scanner.currentIndex = before
                if letter == "M" { letter = "L" } else if letter == "m" { letter = "l" }
            }
            let start = letter.isLowercase ? point : .zero
            func place() -> CGPoint { CGPoint(x: start.x + number(), y: start.y + number()) }
            var turn: CGPoint?
            switch letter.uppercased() {
            case "M": point = place(); begin = point; path.move(to: point)
            case "L": point = place(); path.addLine(to: point)
            case "H": point.x = start.x + number(); path.addLine(to: point)
            case "V": point.y = start.y + number(); path.addLine(to: point)
            case "C":
                let first = place(), second = place()
                point = place()
                path.addCurve(to: point, control1: first, control2: second)
            case "Q":
                let bend = place()
                point = place()
                path.addQuadCurve(to: point, control: bend)
                turn = bend
            case "T":
                let bend = CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
                point = place()
                path.addQuadCurve(to: point, control: bend)
                turn = bend
            case "A":
                let radius = CGSize(width: number(), height: number())
                _ = number()    // The drawings turn no ellipse.
                let large = number() != 0, sweep = number() != 0, end = place()
                arc(path, from: point, to: end, radius, large: large, sweep: sweep)
                point = end
            case "Z": path.closeSubpath(); point = begin
            default: assertionFailure("path letter \(letter)"); return path
            }
            control = turn ?? point
        }
        return path
    }

    /// The end points give the centre, as the SVG specification has it (appendix B.2.4).
    private static func arc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, _ radius: CGSize, large: Bool, sweep: Bool) {
        // On a circle of radius 1.
        let x = (from.x - to.x) / 2 / radius.width, y = (from.y - to.y) / 2 / radius.height
        let far = x * x + y * y
        guard far > 0 else { return }
        // Radii that do not reach both points grow until they do.
        let grown = max(1, far.squareRoot())
        let away = (max(0, grown * grown - far) / far).squareRoot() * (large == sweep ? -1 : 1)
        let centre = CGPoint(x: away * y, y: -away * x)
        let place = CGAffineTransform(translationX: (from.x + to.x) / 2, y: (from.y + to.y) / 2).scaledBy(x: radius.width, y: radius.height)
        path.addArc(center: centre, radius: grown, startAngle: atan2(y - centre.y, x - centre.x),
                    endAngle: atan2(-y - centre.y, -x - centre.x), clockwise: !sweep, transform: place)
    }
}
