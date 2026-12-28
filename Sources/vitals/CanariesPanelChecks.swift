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
        try checkWarning()
        try checkGallery()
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
            try expect(([scene.singAll, scene.testRuns] + scene.birds).allSatisfy(\.canBecomeKeyView), "Tab passes a bird or the button.")
            try expect(scene.subviews.allSatisfy { scene.bounds.contains($0.frame) }, "something stands outside the window.")

            try expect(scene.birds[1].accessibilityPerformPress(), "a bird takes no press.")
            wait(1) { scene.birds[1].isSinging }
            try expect(scene.birds.map(\.isSinging) == [false, true, false, false, false]
                           && scene.birds[1].accessibilityValue() as? String == "singing", "not the pressed bird alone sings.")
            wait(Canaries.singingSeconds + 2) { !scene.birds[1].isSinging }
            try expect(!scene.birds[1].isSinging, "a bird does not stop by itself.")

            var opened = 0
            panel.openTestRuns = { opened += 1 }
            scene.testRuns.performClick(nil)
            try expect(opened == 1, "Test runs opens nothing.")
            let rows = TestRunsMenu.menu(TestRunLog(TestRunLog.example, now: TestRunLog.exampleDate)).items
            try expect(rows.contains { $0.title.contains("@localOrchestrator-7 · bun test in shop · 40 s") && $0.toolTip?.hasPrefix("Would be told: ") == true },
                       "the list of test runs reads \(rows.map(\.title)).")

            scene.singAll.performClick(nil)
            wait(4) { scene.birds.allSatisfy(\.isSinging) }
            try expect(scene.birds.allSatisfy(\.isSinging), "they do not all sing.")
            feature.toggle(activating: false)
            try expect(!panel.isVisible && !scene.birds.contains(where: \.isSinging), "a closed window sings on.")
        }
        wait(2) { feature.panel == nil && gone == nil }
        try expect(feature.panel == nil && gone == nil, "a closed window keeps its views.")
    }

    private static let paintings = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../pictures/canaries")

    private static func checkGallery() throws {
        func key(_ code: UInt16, _ special: NSEvent.SpecialKey) throws -> NSEvent {
            let text = String(special.unicodeScalar)
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                               characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { throw CommandError.failure("Canaries: no key event.") }
            return event
        }
        let panel = CanariesPanel(sound: nil, paintings: paintings)
        weak var gone: CanaryGallery?
        try autoreleasepool {
            panel.scene.paintings.performClick(nil)
            guard let gallery = panel.gallery, panel.contentView === gallery else { throw CommandError.failure("Canaries: Pictures opens no gallery.") }
            gone = gallery
            gallery.layoutSubtreeIfNeeded()
            let shown = gallery.shown
            try expect(!shown.isMissing && shown.accessibilityRole() == .image && shown.accessibilityValue() as? String == "1 of 9"
                           && shown.accessibilityLabel()?.hasPrefix("Three in the garden.") == true, "the first picture is not the three in the garden.")
            try expect(gallery.thumbs.map(\.isChosen).filter { $0 }.count == 1 && gallery.thumbs[0].isChosen
                           && ([gallery.birds, gallery.previous, gallery.next] as [NSView] + gallery.thumbs).allSatisfy(\.canBecomeKeyView),
                       "Tab passes something in the gallery, or not one picture is marked.")
            try expect(gallery.subviews.allSatisfy { gallery.bounds.contains($0.frame) }, "something stands outside the gallery.")
            panel.keyDown(with: try key(123, .leftArrow))
            try expect(gallery.index == 8, "the left arrow does not lead to the last picture.")
            panel.keyDown(with: try key(124, .rightArrow))
            gallery.next.performClick(nil)
            try expect(gallery.index == 1, "Next and the right arrow do not lead on.")
            _ = gallery.thumbs[4].accessibilityPerformPress()
            gallery.layoutSubtreeIfNeeded()
            // Whole: what is drawn has the proportions of the file.
            guard let image = shown.layer?.contents else { throw CommandError.failure("Canaries: no picture is drawn.") }
            let drawn = image as! CGImage
            try expect(gallery.index == 4 && shown.layer?.contentsGravity == .resizeAspect
                           && abs(Double(drawn.width) / Double(drawn.height) - 1_400.0 / 1_105) < 0.01, "a picture is cut or stretched.")
            gallery.birds.performClick(nil)
            try expect(panel.gallery == nil && panel.contentView === panel.scene, "Birds does not lead back.")
        }
        wait(2) { gone == nil }
        try expect(gone == nil, "the gallery stays in memory after the way back.")

        let empty = CanaryGallery(folder: URL(fileURLWithPath: "/nowhere"))
        empty.layoutSubtreeIfNeeded()
        try expect(empty.shown.isMissing && (empty.shown.accessibilityValue() as? String)?.contains(CanaryGallery.missing) == true,
                   "a missing picture is not said.")
    }

    /// The bird that warns comes by itself, takes no keyboard, and goes with the load or when it is closed.
    private static func checkWarning() throws {
        let feature = CanariesFeature()
        var changes = 0
        feature.onStatusChange = { changes += 1 }
        let sample = MenuInteractionChecks.processSnapshot()
        let busy = Snapshot(cpuPercent: 800, attributedCpuPercent: sample.attributedCpuPercent, cores: 10,
                            memory: sample.memory, disk: sample.disk, processes: sample.processes)
        let run = TestRun(pid: 7, command: "dotnet test", cpuPercent: 600, seconds: 60)
        var looks = 0
        func read(_ now: Double, _ runs: [TestRun]) { feature.record(busy, now: now, heat: 0, runs: { _ in looks += 1; return runs }, mayShow: { true }) }
        for now in stride(from: 0.0, to: 30, by: 5) { read(now, [run]) }
        try expect(looks == 0 && feature.warningPanel == nil && changes == 0, "command lines are read before the load has lasted.")
        read(30, [run])
        guard let panel = feature.warningPanel, panel.isVisible else { throw CommandError.failure("Canaries: no bird warns.") }
        try expect(!panel.isKeyWindow && panel.styleMask.contains(.nonactivatingPanel), "the bird takes the keyboard.")
        try expect(panel.contentView?.accessibilityLabel() == CanaryWarning(load: 0.8, cores: 10, runs: [run]).spoken,
                   "VoiceOver does not hear what the bird says.")
        try expect(feature.slice.entry()?.status.badge == "!" && changes == 1, "the button does not say that a bird warns.")
        panel.closeButton.performClick(nil)
        try expect(!panel.isVisible, "Close does not close the bird.")
        read(35, [run])
        try expect(feature.warningPanel?.isVisible != true, "a closed bird comes back for the same run.")
        for now in stride(from: 40.0, to: 60, by: 5) { read(now, []) }
        try expect(feature.slice.entry()?.status.badge == nil && changes == 2, "the button warns on when the tests are over.")
    }

    static func writePreviews(to directory: URL) throws -> [String] {
        func write(_ name: String, _ change: (CanaryScene) -> Void) throws -> String {
            let panel = CanariesPanel(sound: nil, paintings: paintings)
            panel.scene.layoutSubtreeIfNeeded()
            change(panel.scene)
            guard let scene = panel.contentView else { throw CocoaError(.fileWriteUnknown) }
            scene.layoutSubtreeIfNeeded()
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
        let warning = CanaryWarningPanel()
        warning.update(.example)
        try warning.png().write(to: directory.appendingPathComponent("canary-warning.png"))
        let runs = MenuListPanel(title: "Test runs", autosaveName: "VitalsTestRunsPreview", width: 560, height: 260,
                                 source: { TestRunsMenu.menu(TestRunLog(TestRunLog.example, now: TestRunLog.exampleDate)) })
        try runs.previewImage()?.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("test-runs.png"))
        return [
            "canary-warning", "test-runs",
            try write("canaries") { _ in },
            try write("gallery") { $0.paintings.performClick(nil) },
            try write("gallery-wide") { scene in
                scene.paintings.performClick(nil)
                let gallery = (scene.paintings.target as? CanariesPanel)?.gallery
                gallery?.show(2)
                _ = gallery?.window?.makeFirstResponder(gallery?.thumbs[5])
            },
            try write("canaries-singing") { $0.birds.forEach { $0.sing() } },
            try write("canaries-focus") { scene in _ = scene.window?.makeFirstResponder(scene.birds[2]) }
        ]
    }
}
