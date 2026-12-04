import AppKit
import VitalsCore

extension Snapshot {
    /// Share of the whole machine: `cpuPercent` counts 100 per core.
    var cpuFraction: Double { clamped((cpuPercent ?? 0) / (Double(max(cores, 1)) * 100)) }
}

extension NSStatusBarButton {
    /// The menu bar says how many checklist items wait for the person, and nothing when none do.
    static func waitingTitle(_ waiting: Int) -> String? {
        waiting > 0 ? "YOU \(waiting)" : nil
    }

    /// Where the count starts, measured from the left edge of the title: its own width back from the
    /// end of the text, plus half of the gap in front of it so a click just beside it still counts.
    static func waitingStart(titleWidth: CGFloat, countWidth: CGFloat, gapWidth: CGFloat) -> CGFloat {
        titleWidth - countWidth - gapWidth / 2
    }

    /// True when a click at this point of the button lands on the count and not on the readings left of it.
    func hitsWaiting(_ point: NSPoint) -> Bool {
        let title = attributedTitle
        guard let count = title.string.range(of: "YOU ", options: .backwards), let cell else { return false }
        let range = NSRange(count.lowerBound..<title.string.endIndex, in: title.string)
        let font = title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? NSFont.menuBarFont(ofSize: 0)
        let gap = NSAttributedString(string: "  ", attributes: [.font: font]).size().width
        let start = Self.waitingStart(titleWidth: title.size().width,
                                      countWidth: title.attributedSubstring(from: range).size().width, gapWidth: gap)
        return bounds.contains(point) && point.x >= cell.titleRect(forBounds: bounds).minX + start
    }

    private static let statusTitleFont = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .medium)

    func updateTitle(_ snapshot: Snapshot, waiting: Int = 0) {
        let cpuFraction = snapshot.cpuFraction
        let diskAvailableGB = Double(snapshot.disk.available) / 1_000_000_000.0
        let ramState = switch snapshot.memory.pressure {
        case .green: "RAM OK"
        case .yellow: "RAM WARN"
        case .red: "RAM CRIT"
        }
        let diskAvailable = diskAvailableGB >= 10
            ? String(format: "%.0fG", diskAvailableGB)
            : String(format: "%.1fG", diskAvailableGB)
        let diskUsedFraction = snapshot.disk.total == 0
            ? 0
            : 1 - Double(snapshot.disk.available) / Double(snapshot.disk.total)
        let cpuText = String(format: " %.0f%%", cpuFraction * 100)
        let diskText = "SSD \(diskAvailable)"
        let you = Self.waitingTitle(waiting)
        let cpuColor = Palette.usage(cpuFraction)
        let diskColor = Palette.usage(diskUsedFraction)
        let plain = you.map { "\(cpuText)  \(ramState)  \(diskText)  \($0)" }
            ?? "\(cpuText)  \(ramState)  \(diskText)"
        let diskOffset = cpuText.utf16.count + 2 + ramState.utf16.count + 2
        let current = attributedTitle
        if current.string == plain,
           current.length > diskOffset,
           (current.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == cpuColor,
           (current.attribute(.foregroundColor, at: diskOffset, effectiveRange: nil) as? NSColor) == diskColor {
            return
        }
        let font = Self.statusTitleFont
        let title = NSMutableAttributedString(
            string: cpuText,
            attributes: [.foregroundColor: cpuColor, .font: font]
        )
        title.append(NSAttributedString(
            string: "  ",
            attributes: [.foregroundColor: Palette.secondary, .font: font]
        ))
        title.append(NSAttributedString(
            string: ramState,
            attributes: [.foregroundColor: Palette.pressure(snapshot.memory.pressure), .font: font]
        ))
        title.append(NSAttributedString(
            string: "  ",
            attributes: [.foregroundColor: Palette.secondary, .font: font]
        ))
        title.append(NSAttributedString(
            string: diskText,
            attributes: [.foregroundColor: diskColor, .font: font]
        ))
        if let you {
            title.append(NSAttributedString(
                string: "  " + you,
                attributes: [.foregroundColor: Palette.amber, .font: font]
            ))
        }
        attributedTitle = title
        toolTip = waiting > 0 ? "Click YOU \(waiting) to open what waits for you. The rest opens the Vitals menu." : nil
    }
}

private struct UsageRowModel {
    let label: String
    let fraction: Double
    let detail: String
}

private struct UsageMenuModel {
    let pressure: Pressure
    let rows: [UsageRowModel]

    init(snapshot: Snapshot) {
        let cpuFraction = snapshot.cpuFraction
        let memoryFraction = fraction(snapshot.memory.used, of: snapshot.memory.total)
        let diskUsed = snapshot.disk.total >= snapshot.disk.available
            ? snapshot.disk.total - snapshot.disk.available
            : 0

        pressure = snapshot.memory.pressure
        rows = [
            UsageRowModel(
                label: "CPU",
                fraction: cpuFraction,
                detail: String(
                    format: "%.0f%% · %.0f%% aggregate",
                    cpuFraction * 100,
                    snapshot.cpuPercent ?? 0
                )
            ),
            UsageRowModel(
                label: "Memory",
                fraction: memoryFraction,
                detail: "\(compactBytes(snapshot.memory.used)) used · \(compactBytes(snapshot.memory.available)) available"
            ),
            UsageRowModel(
                label: "Disk",
                fraction: fraction(diskUsed, of: snapshot.disk.total),
                detail: "\(compactDiskBytes(snapshot.disk.available)) available · \(compactDiskBytes(snapshot.disk.free)) free now"
            )
        ]
    }
}

@MainActor
final class VitalsDashboardView: NSView {
    private let sectionLabel = NSTextField(labelWithString: "SYSTEM HEALTH")
    private let pressureBadge = NSTextField(labelWithString: "")
    private let relayButton: RelayButton
    private let placementButton: PlacementButton
    private let cpuRow = MetricBarView()
    private let memoryRow = MetricBarView()
    private let diskRow = MetricBarView()

    init(snapshot: Snapshot, onRelay: @escaping () -> Void = {}, onPlacement: @escaping () -> Void) {
        relayButton = RelayButton(action: onRelay)
        placementButton = PlacementButton(action: onPlacement)
        super.init(frame: NSRect(x: 0, y: 0, width: 352, height: 164))

        sectionLabel.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        sectionLabel.textColor = Palette.secondary

        pressureBadge.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        pressureBadge.alignment = .center
        pressureBadge.drawsBackground = true
        pressureBadge.wantsLayer = true
        pressureBadge.layer?.cornerRadius = 8
        pressureBadge.layer?.masksToBounds = true

        addSubview(sectionLabel)
        addSubview(pressureBadge)
        addSubview(relayButton)
        addSubview(placementButton)
        addSubview(cpuRow)
        addSubview(memoryRow)
        addSubview(diskRow)
        update(snapshot)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func update(_ snapshot: Snapshot) {
        let model = UsageMenuModel(snapshot: snapshot)
        for (view, row) in zip([cpuRow, memoryRow, diskRow], model.rows) {
            view.update(
                title: row.label,
                detail: row.detail,
                fraction: row.fraction,
                color: Palette.usage(row.fraction)
            )
        }

        let pressureColor = Palette.pressure(model.pressure)
        pressureBadge.stringValue = model.pressure.rawValue.uppercased()
        pressureBadge.textColor = pressureColor
        pressureBadge.backgroundColor = pressureColor.withAlphaComponent(0.13)
    }

    func updateRelay(_ state: HostedAgentsControl.State, title: String) {
        relayButton.update(state, title: title)
    }

    override func layout() {
        super.layout()
        sectionLabel.frame = NSRect(x: 16, y: 141, width: bounds.width - 216, height: 14)
        relayButton.frame = NSRect(x: bounds.width - 196, y: 139, width: 78, height: 17)
        pressureBadge.frame = NSRect(x: bounds.width - 112, y: 139, width: 60, height: 17)
        placementButton.frame = NSRect(x: bounds.width - 42, y: 135, width: 26, height: 26)
        cpuRow.frame = NSRect(x: 16, y: 93, width: bounds.width - 32, height: 42)
        memoryRow.frame = NSRect(x: 16, y: 49, width: bounds.width - 32, height: 42)
        diskRow.frame = NSRect(x: 16, y: 5, width: bounds.width - 32, height: 42)
    }
}

/// Hosted agents at a glance: grey while off (the default), amber while connecting,
/// mint when connected and coral only when the link token is missing.
@MainActor
private final class RelayButton: NSView {
    private let label = NSTextField(labelWithString: "")
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        label.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        label.alignment = .center
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Hosted agents")
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(press)))
        update(.off, title: "Hosted agents · Off")
    }

    required init?(coder: NSCoder) { return nil }

    func update(_ state: HostedAgentsControl.State, title: String) {
        let (text, color, hint): (String, NSColor, String) = switch state {
        case .off: ("RELAY OFF", Palette.secondary, "Click to turn on.")
        case .connecting: ("RELAY …", Palette.amber, "Click to turn off.")
        case .connected: ("RELAY ON", Palette.mint, "Click to turn off.")
        case .notSetUp: ("RELAY SETUP", Palette.coral, "Register the Agents Relay Link Token first.")
        }
        label.stringValue = text
        label.textColor = color
        layer?.backgroundColor = color.withAlphaComponent(0.13).cgColor
        toolTip = "\(title). \(hint) Copy relay passphrase is in the Hosted agents submenu."
        setAccessibilityValue(text)
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 1, width: bounds.width, height: 14)
    }

    @objc private func press() { action() }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

@MainActor
private final class PlacementButton: NSView {
    private let icon = NSImageView()
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Palette.blue.withAlphaComponent(0.16).cgColor
        layer?.cornerRadius = 13
        icon.image = NSImage(systemSymbolName: "antenna.radiowaves.left.and.right",
                             accessibilityDescription: nil)
        icon.contentTintColor = Palette.blue
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        toolTip = "Placement · measure upload speed and ping"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Placement")
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(press)))
    }

    required init?(coder: NSCoder) { return nil }

    override func layout() {
        super.layout()
        icon.frame = bounds.insetBy(dx: 5, dy: 5)
    }

    @objc private func press() { action() }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

@MainActor
final class MetricBarView: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let track = NSView()
    private let fill = NSView()
    private var progress = 0.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = Palette.primary
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        detailLabel.textColor = Palette.secondary
        detailLabel.alignment = .right
        detailLabel.lineBreakMode = .byTruncatingHead

        track.wantsLayer = true
        track.layer?.backgroundColor = Palette.track.cgColor
        track.layer?.cornerRadius = 4
        track.layer?.masksToBounds = true
        fill.wantsLayer = true
        fill.layer?.cornerRadius = 4
        fill.layer?.masksToBounds = true

        track.addSubview(fill)
        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(track)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func update(title: String, detail: String, fraction: Double, color: NSColor) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        progress = clamped(fraction)
        fill.layer?.backgroundColor = color.cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let gap: CGFloat = 8
        let minimumTitleWidth: CGFloat = 72
        let measuredDetailWidth = (detailLabel.stringValue as NSString).size(
            withAttributes: [.font: detailLabel.font as Any]
        ).width + 12
        let detailWidth = min(
            ceil(measuredDetailWidth),
            max(0, bounds.width - minimumTitleWidth - gap)
        )
        let titleWidth = max(0, bounds.width - detailWidth - gap)
        titleLabel.frame = NSRect(x: 0, y: 22, width: titleWidth, height: 17)
        detailLabel.frame = NSRect(
            x: titleWidth + gap,
            y: 22,
            width: detailWidth,
            height: 16
        )
        track.frame = NSRect(x: 0, y: 6, width: bounds.width, height: 8)
        fill.frame = NSRect(x: 0, y: 0, width: track.bounds.width * progress, height: track.bounds.height)
    }
}

func clamped(_ value: Double) -> Double {
    min(max(value, 0), 1)
}

private func fraction(_ numerator: UInt64, of denominator: UInt64) -> Double {
    guard denominator > 0 else { return 0 }
    return clamped(Double(numerator) / Double(denominator))
}

/// Disk space, in decimal units as Finder counts it.
func compactDiskBytes(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
}
