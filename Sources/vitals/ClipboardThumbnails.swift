import AppKit
import ImageIO
import VitalsCore
import VitalsKernel

/// ImageIO downsamples directly from the PNG. Cells that show the same image
/// share the decode, including while the first request is still running.
@MainActor
final class ClipboardThumbnails {
    static let maxWidth: CGFloat = 96
    static let maxHeight: CGFloat = 44
    private let folder: URL
    private var tasks: [String: Task<CGImage?, Never>] = [:]

    init(folder: URL) {
        self.folder = folder
    }

    func thumbnail(for image: ClipboardImage) async -> NSImage? {
        let width = CGFloat(max(1, image.width))
        let height = CGFloat(max(1, image.height))
        let scale = min(Self.maxWidth / width, Self.maxHeight / height, 1)
        let size = NSSize(width: max(1, width * scale), height: max(1, height * scale))
        // One thumbnail serves both Retina and standard displays.
        let pixels = Int(ceil(max(size.width, size.height) * 2))
        let task: Task<CGImage?, Never>
        if let cached = tasks[image.digest] {
            task = cached
        } else {
            let folder = self.folder
            task = Task.detached(priority: .userInitiated) {
                guard let data = ClipboardStore.imageData(digest: image.digest, in: folder),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            tasks[image.digest] = task
        }
        let decoded = await task.value
        guard !task.isCancelled else { return nil }
        guard let decoded else {
            if tasks[image.digest] == task { tasks.removeValue(forKey: image.digest) }
            return nil
        }
        return NSImage(cgImage: decoded, size: size)
    }

    func forget(except digests: Set<String>) {
        for digest in tasks.keys where !digests.contains(digest) {
            tasks.removeValue(forKey: digest)?.cancel()
        }
    }

    func forgetAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
