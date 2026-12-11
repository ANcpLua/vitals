import AppKit
import VitalsCore

extension Snapshot {
    /// Share of the whole machine: `cpuPercent` counts 100 per core.
    var cpuFraction: Double { clamped((cpuPercent ?? 0) / (Double(max(cores, 1)) * 100)) }
}

extension NSStatusBarButton {
    private static let statusTitleFont = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .medium)

    func updateTitle(_ snapshot: Snapshot) {
        let cpuFraction = snapshot.cpuFraction
        let ramState = switch snapshot.memory.pressure {
        case .green: "RAM OK"
        case .yellow: "RAM WARN"
        case .red: "RAM CRIT"
        }
        let diskFree = compactMenuBarDiskBytes(snapshot.disk.free)
        let diskUsedFraction = snapshot.disk.usedFraction
        let cpuText = String(format: " %.0f%%", cpuFraction * 100)
        let diskText = "SSD \(diskFree)"
        let cpuColor = Palette.usage(cpuFraction)
        let diskColor = Palette.usage(diskUsedFraction)
        let plain = "\(cpuText)  \(ramState)  \(diskText)"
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
        attributedTitle = title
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
        // At 10.5 points the memory line lost its first letters in the System window.
        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        detailLabel.textColor = Palette.secondary
        detailLabel.alignment = .right
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.allowsDefaultTighteningForTruncation = true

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

/// Disk space, in decimal units as Finder counts it.
func compactDiskBytes(_ bytes: UInt64) -> String {
    String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
}

/// Compact decimal gigabytes for the menu bar ("47G", "9.5G"), avoiding "10.0G" at 9.95 GB.
func compactMenuBarDiskBytes(_ bytes: UInt64) -> String {
    let gb = Double(bytes) / 1_000_000_000.0
    return gb >= 9.95
        ? String(format: "%.0fG", gb)
        : String(format: "%.1fG", gb)
}

/// Disk detail for the System window and low-disk alerts: real free first, plus purgeable when >= 0.05 GB.
func diskDetail(_ disk: DiskView) -> String {
    let free = "\(compactDiskBytes(disk.free)) free"
    guard disk.purgeable >= 50_000_000 else { return free }
    return "\(free) · +\(compactDiskBytes(disk.purgeable)) purgeable"
}
