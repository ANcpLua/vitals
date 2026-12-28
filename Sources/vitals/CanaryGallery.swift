import AppKit
import ImageIO
import VitalsCore

/// The gallery in the Canaries window: one picture whole, its caption, and small ones to choose from. It exists only while
/// it is shown, holds the one picture in the size of its place, and changes only when somebody chooses.
@MainActor
final class CanaryGallery: NSView {
    static let missing = "This picture is missing. It comes back when Vitals is installed again."
    /// White like the paper's edge in the first picture, so that an upright one looks at home too.
    private static let ground = NSColor.white

    let birds = CanaryButton(title: "Birds", target: nil, action: nil)
    let previous = CanaryButton(title: "Previous", target: nil, action: nil)
    let next = CanaryButton(title: "Next", target: nil, action: nil)
    let shown: CanaryPaintingView
    let thumbs: [CanaryThumb]
    private let caption = NSTextField(labelWithString: "")
    private(set) var index = 0

    /// - Parameter folder: Where the pictures lie, in the app or, for checks, in the checkout.
    init(folder: URL) {
        shown = CanaryPaintingView(folder: folder)
        thumbs = CanaryPainting.all.map { CanaryThumb($0, folder: folder) }
        super.init(frame: NSRect(origin: .zero, size: CanaryScene.design))
        wantsLayer = true
        layer?.backgroundColor = Self.ground.cgColor
        for view in [birds, previous, shown, next, caption] + thumbs { addSubview(view) }
        for button in [birds, previous, next] {
            button.isBordered = false
            button.focusRingType = .none
            button.target = self
        }
        previous.action = #selector(previousPressed)
        next.action = #selector(nextPressed)
        caption.textColor = CanaryArt.ink
        caption.alignment = .center
        // The picture says its caption itself.
        caption.setAccessibilityElement(false)
        for (index, thumb) in thumbs.enumerated() { thumb.press = { [weak self] in self?.show(index) } }
        show(0)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func previousPressed() { show(CanaryPainting.step(from: index, by: -1)) }
    @objc private func nextPressed() { show(CanaryPainting.step(from: index, by: 1)) }

    func show(_ index: Int) {
        self.index = index
        shown.show(index)
        caption.stringValue = "\(CanaryPainting.all[index].caption) · \(CanaryPainting.place(index))"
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
        caption.font = CanaryScene.font(22 * scale, .semibold)
        place(birds, 18, 18, 130, 60)
        place(shown, 158, 24, 884, 616)
        place(previous, 18, 302, 130, 60)
        place(next, 1_052, 302, 130, 60)
        place(caption, 158, 650, 884, 34)
        let gap: CGFloat = 10, side: CGFloat = 116
        let first = (CanaryScene.design.width - CGFloat(thumbs.count) * side - CGFloat(thumbs.count - 1) * gap) / 2
        for (index, thumb) in thumbs.enumerated() { place(thumb, first + CGFloat(index) * (side + gap), 700, side, side) }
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

/// The large picture. VoiceOver reads what it shows and which one it is.
@MainActor
final class CanaryPaintingView: NSView {
    private let folder: URL
    private var index = 0
    private var drawn: (index: Int, pixels: CGFloat)?
    private let words = NSTextField(wrappingLabelWithString: "")
    private(set) var isMissing = false

    init(folder: URL) {
        self.folder = folder
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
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

    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        // While the window is being resized the picture is stretched as a whole, and read again at the end.
        let pixels = (max(bounds.width, bounds.height) * (window?.backingScaleFactor ?? 2)).rounded()
        words.font = CanaryScene.font(max(13, bounds.height / 28), .medium)
        words.frame = NSRect(x: bounds.width * 0.15, y: bounds.midY - 40, width: bounds.width * 0.7, height: 80)
        guard pixels > 0, drawn?.index != index || (drawn?.pixels != pixels && !inLiveResize) else { return }
        drawn = (index, pixels)
        let image = CanaryPaintingFile.image(CanaryPainting.all[index], in: folder, pixels: pixels)
        isMissing = image == nil
        words.stringValue = isMissing ? CanaryGallery.missing : ""
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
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
    private let picture = CALayer()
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
        picture.contentsGravity = .resizeAspect
        frameLine.borderColor = CanaryArt.ink.cgColor
        frameLine.cornerRadius = 6
        frameLine.isHidden = true
        [picture, frameLine].forEach { layer?.addSublayer($0) }
        layer?.cornerRadius = 10
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let pixels = (bounds.width * (window?.backingScaleFactor ?? 2)).rounded()
        unanimated {
            picture.frame = bounds.insetBy(dx: bounds.width * 0.1, dy: bounds.width * 0.1)
            if pixels > 0, picture.contents == nil || (drawn != pixels && !inLiveResize) {
                drawn = pixels
                picture.contents = CanaryPaintingFile.image(painting, in: folder, pixels: pixels)
            }
            // Around the picture itself, which is wider or higher than its square.
            var box = picture.frame
            if let image = picture.contents, CFGetTypeID(image as CFTypeRef) == CGImage.typeID {
                let size = CGSize(width: (image as! CGImage).width, height: (image as! CGImage).height)
                let scale = min(box.width / size.width, box.height / size.height)
                box = box.insetBy(dx: (box.width - size.width * scale) / 2, dy: (box.height - size.height * scale) / 2)
            }
            frameLine.borderWidth = 4
            frameLine.frame = box.insetBy(dx: -6, dy: -6)
        }
    }

    override func accessibilityValue() -> Any? { isChosen ? "chosen" : "not chosen" }
    override func isAccessibilitySelected() -> Bool { isChosen }
}
