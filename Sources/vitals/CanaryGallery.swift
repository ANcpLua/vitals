import AppKit
import ImageIO
import VitalsCore

/// The gallery in the Canaries window: one picture whole, its caption, and small ones to choose from. It exists only while
/// it is shown, holds the one picture in the size of its place, and changes only when somebody chooses.
@MainActor
final class CanaryGallery: NSView {
    static let missing = "This picture is missing. It comes back when Vitals is installed again."
    /// A calm warm wall. The pictures hang on it as prints with a white margin, so an upright one looks at home too.
    private static let wall = [CanaryArt.color(0xfffaf0).cgColor, CanaryArt.color(0xf3e6cf).cgColor]

    let birds = CanaryButton(title: "Birds", target: nil, action: nil)
    let previous = CanaryButton(title: "Previous", target: nil, action: nil)
    let next = CanaryButton(title: "Next", target: nil, action: nil)
    let shown: CanaryPaintingView
    let thumbs: [CanaryThumb]
    private let caption = NSTextField(labelWithString: "")
    private let text = NSTextField(labelWithString: "")
    private let credit = NSTextField(labelWithString: CanaryPainting.credit)
    private let ground = CAGradientLayer()
    private(set) var index = 0

    /// - Parameter folder: Where the pictures lie, in the app or, for checks, in the checkout.
    init(folder: URL) {
        shown = CanaryPaintingView(folder: folder)
        thumbs = CanaryPainting.all.map { CanaryThumb($0, folder: folder) }
        super.init(frame: NSRect(origin: .zero, size: CanaryScene.design))
        wantsLayer = true
        ground.colors = Self.wall
        // A view that counts upwards: the light comes from above.
        ground.startPoint = CGPoint(x: 0.5, y: 1)
        ground.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(ground)
        for view in [birds, previous, shown, next, caption, text] + thumbs + [credit] { addSubview(view) }
        for button in [birds, previous, next] {
            button.isQuiet = true
            button.isBordered = false
            button.focusRingType = .none
            button.target = self
        }
        previous.action = #selector(previousPressed)
        next.action = #selector(nextPressed)
        for label in [caption, text, credit] {
            label.textColor = CanaryArt.ink
            label.alignment = .center
        }
        // The picture says these itself.
        [caption, text].forEach { $0.setAccessibilityElement(false) }
        for (index, thumb) in thumbs.enumerated() { thumb.press = { [weak self] in self?.show(index) } }
        show(0)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func previousPressed() { show(CanaryPainting.step(from: index, by: -1)) }
    @objc private func nextPressed() { show(CanaryPainting.step(from: index, by: 1)) }

    func show(_ index: Int) {
        self.index = index
        shown.show(index)
        caption.stringValue = CanaryPainting.all[index].caption
        text.stringValue = "\(CanaryPainting.all[index].text) · \(CanaryPainting.place(index))"
        for (other, thumb) in thumbs.enumerated() { thumb.isChosen = other == index }
    }

    /// Left and right, wherever the keyboard is in the gallery.
    func take(_ event: NSEvent) -> Bool {
        switch event.specialKey {
        case .leftArrow?: previousPressed()
        case .rightArrow?: nextPressed()
        default: return false
        }
        return true
    }

    override func layout() {
        super.layout()
        let scale = bounds.width / CanaryScene.design.width
        func place(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: x * scale, y: bounds.height - (y + height) * scale, width: width * scale, height: height * scale)
        }
        for button in [birds, previous, next] { button.font = CanaryScene.font(19 * scale, .semibold) }
        caption.font = CanaryScene.font(30 * scale, .semibold, .serif)
        text.font = CanaryScene.font(18 * scale, .regular, .serif)
        credit.font = CanaryScene.font(15 * scale, .regular)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ground.frame = bounds
        CATransaction.commit()
        place(birds, 18, 18, 130, 60)
        place(shown, 158, 10, 884, 596)
        place(previous, 18, 302, 130, 60)
        place(next, 1_052, 302, 130, 60)
        place(caption, 158, 606, 884, 40)
        place(text, 58, 647, 1_084, 26)
        place(credit, 158, 804, 884, 22)
        let gap: CGFloat = 12, side: CGFloat = 114
        let first = (CanaryScene.design.width - CGFloat(thumbs.count) * side - CGFloat(thumbs.count - 1) * gap) / 2
        for (index, thumb) in thumbs.enumerated() { place(thumb, first + CGFloat(index) * (side + gap), 684, side, side) }
    }
}

/// Reads a picture no larger than it is drawn. The whole picture, never a part.
@MainActor
enum CanaryPaintingFile {
    /// In the packed app, also when it is called through a link.
    static var folder: URL { AdapterSlices.contents.appendingPathComponent("Resources/canaries", isDirectory: true) }

    static func image(_ painting: CanaryPainting, in folder: URL, pixels: CGFloat) -> CGImage? {
        guard pixels >= 1, let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(painting.file) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary)
    }
}

/// A picture as a print: whole and as it is, on white paper that lies a little above the wall.
@MainActor
private final class CanaryPrint {
    private let paper = CALayer()
    private let picture = CALayer()
    var image: CGImage? {
        didSet {
            picture.contents = image
            paper.isHidden = image == nil
        }
    }

    init(in layer: CALayer?) {
        paper.backgroundColor = NSColor.white.cgColor
        paper.shadowColor = CanaryArt.color(0x5a4326).cgColor
        picture.contentsGravity = .resizeAspect
        paper.addSublayer(picture)
        layer?.addSublayer(paper)
    }

    /// - Returns: Where the paper lies.
    @discardableResult
    func place(in room: CGRect, margin: CGFloat, shadow: CGFloat) -> CGRect {
        guard let image else { return room }
        let inside = room.insetBy(dx: margin, dy: margin)
        let scale = min(inside.width / CGFloat(image.width), inside.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        paper.frame = CGRect(x: room.midX - size.width / 2 - margin, y: room.midY - size.height / 2 - margin,
                             width: size.width + 2 * margin, height: size.height + 2 * margin)
        picture.frame = paper.bounds.insetBy(dx: margin, dy: margin)
        paper.shadowPath = CGPath(rect: paper.bounds, transform: nil)
        paper.shadowOpacity = 0.28
        paper.shadowRadius = shadow
        paper.shadowOffset = CGSize(width: 0, height: -shadow * 0.45)
        paper.borderColor = CanaryArt.ink.cgColor
        paper.borderWidth = Palette.increaseContrast ? 1 : 0
        return paper.frame
    }
}

/// The large picture. VoiceOver reads what it shows and which one it is.
@MainActor
final class CanaryPaintingView: NSView {
    private let folder: URL
    private var index = 0
    private var drawn: (index: Int, pixels: CGFloat)?
    private let words = NSTextField(wrappingLabelWithString: "")
    private lazy var print = CanaryPrint(in: layer)
    var image: CGImage? { print.image }
    private(set) var isMissing = false

    init(folder: URL) {
        self.folder = folder
        super.init(frame: .zero)
        wantsLayer = true
        words.textColor = CanaryArt.ink
        words.alignment = .center
        words.setAccessibilityElement(false)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ index: Int) {
        self.index = index
        needsLayout = true
        let painting = CanaryPainting.all[index]
        setAccessibilityLabel("\(painting.caption). \(painting.text)")
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func accessibilityValue() -> Any? { CanaryPainting.place(index) + (isMissing ? ". " + CanaryGallery.missing : "") }

    override func layout() {
        super.layout()
        // While the window is being resized the picture is stretched as a whole, and read again at the end.
        let pixels = (max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2)).rounded()
        words.font = CanaryScene.font(max(13, bounds.height / 28), .medium)
        words.frame = NSRect(x: bounds.width * 0.15, y: bounds.midY - 40, width: bounds.width * 0.7, height: 80)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if pixels > 0, drawn?.index != index || (drawn?.pixels != pixels && !inLiveResize) {
            drawn = (index, pixels)
            print.image = CanaryPaintingFile.image(CanaryPainting.all[index], in: folder, pixels: pixels)
            isMissing = print.image == nil
            words.stringValue = isMissing ? CanaryGallery.missing : ""
        }
        // With room for the shadow.
        print.place(in: bounds.insetBy(dx: bounds.height * 0.03, dy: bounds.height * 0.03), margin: bounds.height * 0.02, shadow: bounds.height * 0.018)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }
}

/// A small picture to choose. A frame marks the chosen one, a thin line around its place the keyboard.
@MainActor
final class CanaryThumb: CanaryPressView {
    private let painting: CanaryPainting
    private let folder: URL
    private lazy var print = CanaryPrint(in: layer)
    private let frameLine = CALayer()
    private var drawn: CGFloat = 0
    override var focusWidth: CGFloat { 2 }
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            unanimated { frameLine.isHidden = !isChosen }
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    init(_ painting: CanaryPainting, folder: URL) {
        self.painting = painting
        self.folder = folder
        super.init(label: painting.caption, help: "Press to see it large.")
        frameLine.borderColor = CanaryArt.ink.cgColor
        frameLine.cornerRadius = 6
        frameLine.isHidden = true
        layer?.addSublayer(frameLine)
        layer?.cornerRadius = 10
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let pixels = (bounds.width * (window?.backingScaleFactor ?? 2)).rounded()
        unanimated {
            if pixels > 0, print.image == nil || (drawn != pixels && !inLiveResize) {
                drawn = pixels
                print.image = CanaryPaintingFile.image(painting, in: folder, pixels: pixels)
            }
            let paper = print.place(in: bounds.insetBy(dx: bounds.width * 0.09, dy: bounds.width * 0.09), margin: bounds.width * 0.035,
                                    shadow: bounds.width * 0.03)
            frameLine.borderWidth = 4
            frameLine.frame = paper.insetBy(dx: -6, dy: -6)
        }
    }

    override func accessibilityValue() -> Any? { isChosen ? "chosen" : "not chosen" }
    override func isAccessibilitySelected() -> Bool { isChosen }
}
