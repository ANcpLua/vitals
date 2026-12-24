import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VitalsCore

/// The one place that reads the screen. A picture stays in memory: ScreenCaptureKit hands over an
/// image, ImageIO encodes into a buffer, and no file is written.
enum ScreenPicture {
    enum Failure: Error { case windowGone, noDisplay, notEncoded }

    /// Whether macOS lets Vitals record the screen, asked without a prompt.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    @MainActor
    static func scene() -> LookScene {
        let front = NSWorkspace.shared.frontmostApplication
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return LookScene(
            locked: LookRules.isLocked(session: CGSessionCopyCurrentDictionary() as? [String: Any]),
            frontApp: front?.localizedName,
            frontBundleID: front?.bundleIdentifier,
            frontWindow: front.flatMap { LookRules.frontWindow(of: $0.processIdentifier, in: windows) }
        )
    }

    /// A JPEG within the limits, of the window that was announced or of every display. A password
    /// manager's windows are left out of the displays, also behind another app. The check sets
    /// `ownWindows`, with which macOS lists this process's windows and needs no permission.
    static func take(_ target: LookTarget, window: UInt32?, ownWindows: Bool = false) async throws -> Data {
        let content = ownWindows ? try await SCShareableContent.currentProcess
            : try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let images: [CGImage]
        switch target {
        case .frontWindow:
            guard let window = content.windows.first(where: { $0.windowID == window }) else { throw Failure.windowGone }
            images = [try await image(of: SCContentFilter(desktopIndependentWindow: window))]
        case .allDisplays:
            let hidden = content.applications.filter { LookRules.isPasswordManager($0.bundleIdentifier) }
            var taken: [CGImage] = []
            for display in content.displays.sorted(by: { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }) {
                taken.append(try await image(of: SCContentFilter(
                    display: display, excludingApplications: hidden, exceptingWindows: [])))
            }
            guard !taken.isEmpty else { throw Failure.noDisplay }
            images = taken
        }
        guard let data = jpeg(images) else { throw Failure.notEncoded }
        return data
    }

    private static func image(of filter: SCContentFilter) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int(filter.contentRect.width * scale))
        configuration.height = max(1, Int(filter.contentRect.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// One JPEG of all images, at most `LookRules.longestSide` pixels long and `maxBytes` heavy. The
    /// quality goes first: small text on a full screen stayed readable at 0.15 and was lost to
    /// scaling (invented text of 13 points, 2026-12-24). Below 0.2 the bytes hardly drop, so the
    /// picture shrinks from there.
    static func jpeg(_ images: [CGImage], maxBytes: Int = LookRules.maxBytes) -> Data? {
        var longest = CGFloat(LookRules.longestSide)
        var qualities = [0.8, 0.65, 0.5, 0.4, 0.3, 0.2]
        while longest >= 64 {
            guard let drawn = drawn(images, longest: longest) else { return nil }
            for quality in qualities {
                guard let data = encoded(drawn, quality: quality) else { return nil }
                if data.count <= maxBytes { return data }
            }
            longest = (longest * 0.92).rounded(.down)
            qualities = [0.3, 0.2]
        }
        return nil
    }

    private static func drawn(_ images: [CGImage], longest: CGFloat) -> CGImage? {
        let (canvas, places) = LookRules.layout(images.map { CGSize(width: $0.width, height: $0.height) }, longest: longest)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        for (image, place) in zip(images, places) {
            // Core Graphics counts from the bottom, the layout from the top.
            context.draw(image, in: CGRect(x: place.minX, y: canvas.height - place.maxY, width: place.width, height: place.height))
        }
        return context.makeImage()
    }

    private static func encoded(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
