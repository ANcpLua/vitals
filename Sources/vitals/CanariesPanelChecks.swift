import AppKit
import VitalsCore

/// The window without a sound: what Tab reaches, what a press does and says, and that nothing is left once it closed.
@MainActor
enum CanariesPanelChecks {
    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CommandError.failure("Canaries: \(message)") }
    }

    private static func wait(_ seconds: Double, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
    }

    static func run() throws {
        let feature = CanariesFeature()
        try expect(feature.panel == nil, "a closed window holds views.")
        weak var gone: CanariesPanel?
        try autoreleasepool {
            feature.toggle(activating: false)
            gone = feature.panel
            guard let panel = feature.panel else { throw CommandError.failure("Canaries: no window.") }
            let scene = panel.scene
            scene.layoutSubtreeIfNeeded()
            try expect(scene.birds.map { $0.accessibilityLabel() } == Canaries.birds.map(\.name)
                           && scene.birds.allSatisfy { $0.accessibilityRole() == .button && $0.accessibilityValue() as? String == "quiet" },
                       "the birds are not five quiet buttons with their names.")
            try expect(scene.pictures.allSatisfy { $0.accessibilityRole() == .image && !($0.accessibilityLabel() ?? "").isEmpty },
                       "a picture has no words for VoiceOver.")
            try expect(([scene.singAll] + scene.birds).allSatisfy(\.canBecomeKeyView), "Tab passes a bird or the button.")
            try expect(scene.subviews.allSatisfy { scene.bounds.contains($0.frame) }, "something stands outside the window.")

            try expect(scene.birds[1].accessibilityPerformPress(), "a bird takes no press.")
            wait(1) { scene.birds[1].isSinging }
            try expect(scene.birds.map(\.isSinging) == [false, true, false, false, false]
                           && scene.birds[1].accessibilityValue() as? String == "singing", "not the pressed bird alone sings.")
            wait(Canaries.singingSeconds + 2) { !scene.birds[1].isSinging }
            try expect(!scene.birds[1].isSinging, "a bird does not stop by itself.")

            scene.singAll.performClick(nil)
            wait(4) { scene.birds.allSatisfy(\.isSinging) }
            try expect(scene.birds.allSatisfy(\.isSinging), "they do not all sing.")
            feature.toggle(activating: false)
            try expect(!panel.isVisible && !scene.birds.contains(where: \.isSinging), "a closed window sings on.")
        }
        wait(2) { feature.panel == nil && gone == nil }
        try expect(feature.panel == nil && gone == nil, "a closed window keeps its views.")
    }

    static func writePreviews(to directory: URL) throws -> [String] {
        func write(_ name: String, _ change: (CanaryScene) -> Void) throws -> String {
            let panel = CanariesPanel(sound: nil)
            let scene = panel.scene
            scene.layoutSubtreeIfNeeded()
            change(scene)
            scene.displayIfNeeded()
            CATransaction.flush()
            // The birds are layers, which a view's own picture leaves out.
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(scene.bounds.width) * 2, pixelsHigh: Int(scene.bounds.height) * 2,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { throw CocoaError(.fileWriteUnknown) }
            context.scaleBy(x: 2, y: 2)
            scene.layer?.render(in: context)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            return name
        }
        return [
            try write("canaries") { _ in },
            try write("canaries-singing") { $0.birds.forEach { $0.sing() } },
            try write("canaries-focus") { scene in _ = scene.window?.makeFirstResponder(scene.birds[2]) }
        ]
    }
}
