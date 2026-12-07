import AppKit
import ImageIO
import VitalsCore
import VitalsKernel

/// macOS exposes a pasteboard change count. Sample it on the main thread
/// and hand each observed payload to the writer in the order it was copied.
@MainActor
final class ClipboardMonitor {
    private(set) var history: ClipboardHistory
    private(set) var lastError: String?
    private(set) var removalError: String?
    let imageFolder: URL
    var onChange: (@MainActor () -> Void)?

    private let pasteboard: NSPasteboard
    private let writer: ClipboardWriter
    private var changeCount: Int
    private var pending: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?
    private var latestAction = 0

    init(url: URL = ClipboardStore.url(), pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        imageFolder = ClipboardStore.imagesURL(for: url)
        changeCount = pasteboard.changeCount
        let stored: ClipboardHistory?
        do {
            stored = try ClipboardStore.read(from: url)
        } catch {
            stored = nil
            lastError = "clipboard.json: \(error.localizedDescription)"
        }
        history = stored ?? .empty
        writer = ClipboardWriter(history: history, url: url, imageFolder: imageFolder)
        if stored != nil {
            pending = Task { [writer] in await writer.pruneOrphans() }
        }
    }

    func start() {
        guard pollTask == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.poll() }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500)) } catch { return }
                guard let self else { return }
                poll()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
    }

    @discardableResult
    func poll() -> Bool {
        let observed = pasteboard.changeCount
        guard observed != changeCount else { return false }
        changeCount = observed
        let types = pasteboard.types ?? []
        guard ClipboardHistory.records(types: types.map(\.rawValue)) else { return false }

        let change: ClipboardChange
        if let text = pasteboard.string(forType: .string),
           text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil {
            change = .text(text)
        } else if types.contains(.png), let data = pasteboard.data(forType: .png) {
            change = .picture(data, isPNG: true)
        } else if types.contains(.tiff), let data = pasteboard.data(forType: .tiff) {
            change = .picture(data, isPNG: false)
        } else {
            return false
        }
        // The owner can change while serving a promised representation.
        guard pasteboard.changeCount == observed else { return false }
        submit(change)
        return true
    }

    /// Publish both representations before returning so the target can paste
    /// immediately, even if Vitals is subsequently restarted.
    @discardableResult
    func copy(_ entry: ClipboardEntry) async -> Bool {
        let item = NSPasteboardItem()
        let change: ClipboardChange
        if let image = entry.image {
            let data = await writer.imageData(for: image.digest)
            guard !Task.isCancelled else { return false }
            guard let data else {
                return copyFailed("clipboard image \(image.digest.prefix(8)) is gone")
            }
            let tiff = await Task.detached(priority: .userInitiated) { NSBitmapImageRep(data: data)?.tiffRepresentation }.value
            item.setData(data, forType: .png)
            if let tiff {
                item.setData(tiff, forType: .tiff)
            }
            // A queued clear or eviction can remove the file before this edit.
            change = .picture(data, isPNG: true)
        } else {
            item.setString(entry.text, forType: .string)
            change = .text(entry.text)
        }
        guard !Task.isCancelled else { return false }
        // The target may have copied again since the last half-second sample.
        poll()
        let ownedChangeCount = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return copyFailed("Could not write to the clipboard") }
        changeCount = ownedChangeCount
        submit(change)
        return true
    }

    func remove(_ entry: ClipboardEntry) -> Task<Void, Never> {
        poll()
        return submit(.remove(entry))
    }

    func clear() {
        poll()
        submit(.clear)
    }

    func flush() async {
        // A poll may have queued another payload while the disk write ran.
        var action: Int
        repeat {
            action = latestAction
            await pending?.value
        } while latestAction != action
    }

    func refresh() async {
        // An immediate hotkey must see the copy that preceded it. A second
        // bar process can also have cleared the index since this one opened.
        if !poll() { submit(.refresh) }
        await flush()
    }

    private func copyFailed(_ message: String) -> Bool {
        latestAction += 1
        lastError = message
        onChange?()
        return false
    }

    @discardableResult
    private func submit(_ change: ClipboardChange) -> Task<Void, Never> {
        let captured = Date()
        let previous = pending
        latestAction += 1
        let action = latestAction
        let task = Task {
            await previous?.value
            let (next, error) = await writer.apply(change, at: captured)
            // An explicit Remove has its own outcome. Polling can already have
            // queued another capture by the time the transaction returns.
            let previousRemovalError = removalError
            switch change {
            case .remove:
                removalError = error.map { "Could not remove entry. \($0)" }
            case .clear where error == nil:
                removalError = nil
            default:
                break
            }
            let newError = action == latestAction ? error : lastError
            guard history != next || lastError != newError || previousRemovalError != removalError else { return }
            history = next
            lastError = newError
            onChange?()
        }
        pending = task
        return task
    }
}

private enum ClipboardChange: Sendable {
    case text(String)
    case picture(Data, isPNG: Bool)
    case remove(ClipboardEntry)
    case clear
    case refresh
}

/// The actor orders captures from this process. The store merges them with
/// the latest index under its lock, including captures from another process.
private actor ClipboardWriter {
    private var history: ClipboardHistory
    private let url: URL
    private let imageFolder: URL
    private var additions = ClipboardHistory.empty
    private var images: [String: Data] = [:]
    private var cleared = false

    init(history: ClipboardHistory, url: URL, imageFolder: URL) {
        self.history = history
        self.url = url
        self.imageFolder = imageFolder
    }

    func pruneOrphans() {
        try? ClipboardStore.pruneOrphans(for: url)
    }

    func imageData(for digest: String) -> Data? {
        images[digest] ?? ClipboardStore.imageData(digest: digest, in: imageFolder)
    }

    func apply(_ change: ClipboardChange, at date: Date) -> (ClipboardHistory, String?) {
        var removal: ClipboardEntry?
        switch change {
        case .text(let text):
            additions = additions.adding(text, at: date)
        case .picture(let data, let isPNG):
            if let (image, png) = preparePicture(data, isPNG: isPNG) {
                additions = additions.adding(image, at: date)
                images[image.digest] = png
            }
        case .clear:
            additions = .empty
            cleared = true
        case .remove(let entry):
            removal = entry
        case .refresh:
            break
        }
        // Failed writes can be retried without retaining evicted payloads.
        let digests = additions.imageDigests
        images = images.filter { digests.contains($0.key) }
        do {
            history = try ClipboardStore.update(at: url, removingImage: removal?.image?.digest) { current in
                var next = applyingAdditions(to: current)
                if let removal {
                    next = next.removing(removal)
                }
                for digest in next.imageDigests {
                    guard let data = images[digest] else { continue }
                    try ClipboardStore.writeImage(data, in: imageFolder)
                }
                return next
            }
            additions = .empty
            images.removeAll()
            cleared = false
            return (history, nil)
        } catch {
            return (applyingAdditions(to: history), "Clipboard history: \(error.localizedDescription)")
        }
    }

    private func applyingAdditions(to stored: ClipboardHistory) -> ClipboardHistory {
        additions.entries.reversed().reduce(cleared ? .empty : stored) { result, entry in
            if let image = entry.image { return result.adding(image, at: entry.capturedAt) }
            return result.adding(entry.text, at: entry.capturedAt)
        }
    }

    private func preparePicture(_ data: Data, isPNG: Bool) -> (ClipboardImage, Data)? {
        let png: Data
        let width: Int
        let height: Int
        if isPNG {
            guard ClipboardHistory.records(imageBytes: data.count),
                  let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
            (png, width, height) = (data, w, h)
        } else {
            guard let rep = NSBitmapImageRep(data: data),
                  let encoded = rep.representation(using: .png, properties: [:]),
                  ClipboardHistory.records(imageBytes: encoded.count) else { return nil }
            (png, width, height) = (encoded, rep.pixelsWide, rep.pixelsHigh)
        }
        guard width > 0, height > 0 else { return nil }
        let image = ClipboardImage(digest: ClipboardStore.digest(png), width: width, height: height, bytes: png.count)
        return (image, png)
    }
}
