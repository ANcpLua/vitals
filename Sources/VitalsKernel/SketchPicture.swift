import CoreGraphics
import Foundation
import ImageIO

/// A paste takes one picture. A sketch on several displays therefore goes to the clipboard as one, with the
/// displays below each other: beside each other it would be so wide that a chat shrinks the writing away.
public enum SketchPicture {
    /// The dark space between two displays, in pixels.
    public static let gap = 24

    /// The PNGs below each other in their order, at their own size and from the same left edge. Nil if one
    /// cannot be read.
    public static func stacked(_ pictures: [Data]) -> Data? {
        let images = pictures.compactMap { data in
            CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
        guard !images.isEmpty, images.count == pictures.count, let width = images.map(\.width).max(),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let height = images.map(\.height).reduce(gap * (images.count - 1), +)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Core Graphics counts from the bottom.
        var top = height
        for image in images {
            top -= image.height
            context.draw(image, in: CGRect(x: 0, y: top, width: image.width, height: image.height))
            top -= gap
        }
        let out = NSMutableData()
        guard let picture = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, picture, nil)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
