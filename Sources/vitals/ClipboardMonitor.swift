import AppKit
import ImageIO
import os
import VitalsCore
import VitalsKernel

/// What one queued change did. `exportError` belongs to an Export, a Clear
/// history or a lower limit; `error` to the stored history itself.
struct ClipboardOutcome: Sendable {
    var summary: ClipboardSummary?
    var error: String?
    var export: ClipboardExportResult?
    var exportError: String?
}

/// macOS exposes a pasteboard change count. Sample it on the main thread
/// and hand each observed payload to the writer in the order it was copied.
/// The history itself stays in the store: this keeps the counts for the menu
/// row and reads a page when the panel asks.
@MainActor
final class ClipboardMonitor {
    private(set) var summary = ClipboardSummary.empty
    private(set) var lastError: String?
    private(set) var removalError: String?
    let imageFolder: URL
    var onChange: (@MainActor () -> Void)?

    /// `defaults write dev.ancplua.vitals ClipboardStoreDirectory -string DIR`
    /// points the menu app at a history in another folder, so the panel can
    /// be tried and shown with synthetic entries. The menu row and the panel
    /// say "test history" while it is set.
    static let storeDirectoryKey = "ClipboardStoreDirectory"

    static func configuredStore(_ defaults: UserDefaults = .standard) -> (url: URL, isTest: Bool) {
        guard let path = defaults.string(forKey: storeDirectoryKey), path.hasPrefix("/") else {
            return (ClipboardStore.url(), false)
        }
        return (URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("clipboard.sqlite"), true)
    }

    /// True while the history is the one from `ClipboardStoreDirectory`.
    let isTestHistory: Bool
    private static let log = Logger(subsystem: "dev.ancplua.vitals", category: "clipboard")
    private let url: URL
    private let pasteboard: NSPasteboard
    private let readAccess: @MainActor () -> ClipboardAccess
    private let writer: ClipboardWriter
    private var changeCount: Int
    private var pending: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?
    private var latestAction = 0
    private var loggedAccess: ClipboardAccess?

    /// `access` replaces the live `NSPasteboard.accessBehavior` in checks.
    init(url: URL = ClipboardStore.url(), isTestHistory: Bool = false, pasteboard: NSPasteboard = .general,
         access: (@MainActor () -> ClipboardAccess)? = nil) {
        self.url = url
        self.isTestHistory = isTestHistory
        self.pasteboard = pasteboard
        readAccess = access ?? { ClipboardAccess(behavior: pasteboard.accessBehavior.rawValue) }
        imageFolder = ClipboardStore.imagesURL(for: url)
        changeCount = pasteboard.changeCount
        writer = ClipboardWriter(url: url, imageFolder: imageFolder)
        submit(.prepare)
    }

    /// Whether macOS lets Vitals read the pasteboard. Read when someone looks
    /// (menu row, panel), and logged when it changes, so `log show` has it.
    var access: ClipboardAccess {
        let access = readAccess()
        if access != loggedAccess {
            loggedAccess = access
            Self.log.notice("pasteboard access: \(String(describing: access), privacy: .public)")
        }
        return access
    }

    func start() {
        guard pollTask == nil else { return }
        _ = access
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
        if let text = pasteboard.string(forType: .string), ClipboardHistory.records(text: text) {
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

    /// The newest `count` entries matching the query, read off the main
    /// thread. Throws `CancellationError` when a newer query replaced it.
    func page(query: String, count: Int) async throws -> ClipboardPage {
        let url = url
        let read = Task.detached(priority: .userInitiated) {
            try ClipboardStore.page(at: url, query: query, count: count, isCancelled: { Task.isCancelled })
        }
        let page = try await withTaskCancellationHandler {
            try await read.value
        } onCancel: {
            read.cancel()
        }
        try Task.checkCancellation()
        return page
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
        // The target may have copied again since the last sample.
        poll()
        let ownedChangeCount = pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return copyFailed("Could not write to the clipboard") }
        changeCount = ownedChangeCount
        submit(change)
        return true
    }

    func remove(_ entry: ClipboardEntry) -> Task<Void, Never> {
        poll()
        let removal = submit(.remove(entry))
        return Task { _ = await removal.value }
    }

    /// Deletes the history without leaving a copy.
    func clear() {
        poll()
        submit(.clear)
    }

    /// Writes the history as Markdown. With `clearing`, the exported entries
    /// are deleted afterwards; a failed export deletes nothing.
    func export(clearing: Bool) async -> ClipboardOutcome {
        poll()
        return await submit(.export(clearing: clearing)).value
    }

    /// A lower limit exports the entries it drops first.
    func setLimit(_ limit: ClipboardLimit) async -> ClipboardOutcome {
        poll()
        return await submit(.limit(limit)).value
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
        // bar process can also have changed the history since this one looked.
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
    private func submit(_ change: ClipboardChange) -> Task<ClipboardOutcome, Never> {
        let captured = Date()
        let previous = pending
        latestAction += 1
        let action = latestAction
        let task = Task { () -> ClipboardOutcome in
            await previous?.value
            let outcome = await writer.apply(change, at: captured)
            // An explicit Remove has its own outcome. Polling can already have
            // queued another capture by the time the transaction returns.
            let previousRemovalError = removalError
            switch change {
            case .remove:
                removalError = outcome.error.map { "Could not remove entry. \($0)" }
            case .clear where outcome.error == nil, .export(clearing: true) where outcome.error == nil:
                removalError = nil
            default:
                break
            }
            let newError = action == latestAction ? outcome.error : lastError
            let newSummary = outcome.summary ?? summary
            // Counts stay equal when a capture at the limit evicts the oldest entry.
            guard change.changesEntries || newSummary != summary || lastError != newError
                || previousRemovalError != removalError else { return outcome }
            summary = newSummary
            lastError = newError
            onChange?()
            return outcome
        }
        pending = Task { _ = await task.value }
        return task
    }
}

private enum ClipboardChange: Sendable {
    case prepare
    case text(String)
    case picture(Data, isPNG: Bool)
    case remove(ClipboardEntry)
    case clear
    case refresh
    case export(clearing: Bool)
    case limit(ClipboardLimit)

    var changesEntries: Bool {
        switch self {
        case .prepare, .refresh, .export(clearing: false): return false
        default: return true
        }
    }
}

/// The actor orders changes from this process. The store applies them to the
/// latest history under its lock, including captures from another process.
private actor ClipboardWriter {
    /// Captures that wait for a failed write are bounded like a history.
    private static let waitingLimit = ClipboardLimit.fiveHundred
    private let url: URL
    private let imageFolder: URL
    private var additions = ClipboardHistory.empty
    private var images: [String: Data] = [:]
    private var cleared = false

    init(url: URL, imageFolder: URL) {
        self.url = url
        self.imageFolder = imageFolder
    }

    func imageData(for digest: String) -> Data? {
        images[digest] ?? ClipboardStore.imageData(digest: digest, in: imageFolder)
    }

    func apply(_ change: ClipboardChange, at date: Date) -> ClipboardOutcome {
        var removal: ClipboardEntry?
        switch change {
        case .text(let text):
            additions = additions.adding(text, at: date, limit: Self.waitingLimit)
        case .picture(let data, let isPNG):
            if let (image, png) = preparePicture(data, isPNG: isPNG) {
                additions = additions.adding(image, at: date, limit: Self.waitingLimit)
                images[image.digest] = png
            }
        case .clear:
            additions = .empty
            cleared = true
        case .remove(let entry):
            removal = entry
        case .prepare, .refresh, .export, .limit:
            break
        }
        // Failed writes can be retried without retaining evicted payloads.
        let digests = additions.imageDigests
        images = images.filter { digests.contains($0.key) }
        var summary: ClipboardSummary
        do {
            if case .prepare = change { try ClipboardStore.prepare(at: url) }
            var edits: [ClipboardEdit] = cleared ? [.clear] : []
            for entry in additions.entries.reversed() {
                if let image = entry.image {
                    edits.append(.addImage(image, at: entry.capturedAt, png: images[image.digest]))
                } else {
                    edits.append(.addText(entry.text, at: entry.capturedAt))
                }
            }
            if let removal { edits.append(.remove(removal)) }
            summary = edits.isEmpty ? try ClipboardStore.summary(at: url) : try ClipboardStore.apply(edits, at: url)
            additions = .empty
            images.removeAll()
            cleared = false
        } catch {
            return ClipboardOutcome(error: "Clipboard history: \(error.localizedDescription)")
        }
        do {
            var export: ClipboardExportResult?
            switch change {
            case .export(let clearing):
                let result = try ClipboardStore.export(at: url, clearing: clearing, now: date)
                (summary, export) = (result.summary, result.export)
            case .limit(let limit):
                (summary, export) = try ClipboardStore.setLimit(limit, at: url, now: date)
            default:
                break
            }
            return ClipboardOutcome(summary: summary, export: export)
        } catch {
            return ClipboardOutcome(summary: summary, exportError: error.localizedDescription)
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
