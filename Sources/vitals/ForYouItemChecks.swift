import AppKit
import VitalsCore

@MainActor
extension ForYouItem {
    /// What decides the click and the spoken name. The click itself is proven on the installed app. A status bar of its own
    /// keeps the check out of the menu bar on screen.
    static func selftest() throws {
        func expect(_ condition: Bool, _ message: String) throws {
            guard condition else { throw CommandError.failure("The light in the menu bar: \(message)") }
        }
        guard let scratch = ScratchDefaults() else { throw CommandError.failure("The self-test could not create its settings.") }
        defer { scratch.remove() }
        var opened = 0
        let item = ForYouItem(statusBar: NSStatusBar(), defaults: scratch.defaults) { opened += 1 }
        item.show(try sample(yellow: 1, green: 12))
        guard let button = item.button else { throw CommandError.failure("The light in the menu bar: it did not come.") }
        try expect(button.accessibilityLabel() == "For you: 1 ready, 12 if you like" && button.title.isEmpty && button.toolTip == nil,
                   "VoiceOver reads \(button.accessibilityLabel() ?? "nothing").")
        try expect(button.target === item && button.action.map { button.sendAction($0, to: button.target) } == true && opened == 1,
                   "a press on it does not open the board once.")
        let before = button.image
        item.show(try sample(red: 1, yellow: 2, green: 12))
        try expect(item.button === button && button.image !== before && button.accessibilityLabel() == "For you: 1 stuck, 2 ready, 12 if you like",
                   "a change made a new item or kept the old words.")
        // On the built-in display there was room for 83 points beside the readings (2027-01-01).
        try expect(button.image.map { $0.size.width <= 70 } == true, "with three colours it is \(button.image?.size.width ?? 0) points wide.")

        // Somebody drags it, and AppKit forgets the place with the item.
        func place() -> Double { scratch.defaults.double(forKey: keptKey) }
        func forget() { for key in [placeKey, keptKey] { scratch.defaults.removeObject(forKey: key) } }
        scratch.defaults.set(300.0, forKey: placeKey)
        item.show(nil)
        try expect(item.button == nil, "it stayed although nothing waits.")
        scratch.defaults.removeObject(forKey: placeKey)
        item.show(try sample(green: 1))
        try expect(place() == 300 && scratch.defaults.double(forKey: placeKey) == 300, "it came back at another place than the one it was dragged to.")
        item.show(nil)

        // The search, with a stand-in for what macOS draws: the readings always, and the light at a place below 400.
        func searching() -> ForYouItem {
            forget()
            let bar = NSStatusBar(), readings = bar.statusItem(withLength: 40)
            return ForYouItem(statusBar: bar, defaults: scratch.defaults, beside: readings, left: { item in
                item === readings ? 415 : item != nil && place() > 0 && place() < 400 ? 500 : nil
            }) {}
        }
        let folded = searching()
        folded.show(try sample(green: 1))
        let end = Date(timeIntervalSinceNow: 10)
        while place() != 257.5, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        try expect(place() == 257.5 && folded.button?.accessibilityLabel() == "For you: 1 if you like", "the search for a place ended at \(place()).")
        folded.show(nil)
        // Everything is ticked while the main thread is busy and the next look is due.
        let gone = searching()
        gone.show(try sample(green: 1))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        Thread.sleep(forTimeInterval: 1)
        gone.show(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        try expect(gone.button == nil && place() == 0, "a look that came too late brought an empty item back.")

        // The same number in each colour differs without the colours too.
        let masks = try [sample(red: 1), sample(yellow: 1), sample(green: 1)].compactMap(\.self).map { light in
            let picture = NSBitmapImageRep(data: picture(light).tiffRepresentation ?? Data())
            return (0..<(picture?.pixelsHigh ?? 0)).flatMap { y in
                (0..<(picture?.pixelsWide ?? 0)).map { x in (picture?.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
            }
        }
        try expect(masks.count == 3 && masks[0] != masks[1] && masks[1] != masks[2] && masks[0] != masks[2], "two colours have the same form.")
    }

    /// The light for so many invented items of each colour.
    private static func sample(red: Int = 0, yellow: Int = 0, green: Int = 0) throws -> ForYou? {
        var list = try WorkChecklist(title: "Example", workspace: "", actor: .user)
        for (colour, count) in [(ChecklistColour.red, red), (.yellow, yellow), (.green, green)] {
            for number in 0..<count { try list.add("Human: \(number)", ask: ChecklistAsk(colour: colour), actor: .user) }
        }
        return ForYou(ChecklistBoard([list]))
    }

    /// With one, two and three colours, above on a dark menu bar and below on a light one, four times as large as there.
    static func previewImage() throws -> NSBitmapImageRep? {
        let pictures = try [sample(green: 3), sample(red: 1), sample(yellow: 1, green: 12), sample(red: 1, yellow: 2, green: 12)]
            .compactMap(\.self).map(picture)
        let bar = NSSize(width: 260, height: 33), scale = 4
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bar.width) * scale, pixelsHigh: Int(bar.height) * 2 * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: bar.width, height: bar.height * 2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for (bottom, white) in [(bar.height, 0.1), (0, 0.93)] {
            NSColor(white: white, alpha: 1).setFill()
            NSRect(origin: NSPoint(x: 0, y: bottom), size: bar).fill()
            var left: CGFloat = 20
            for picture in pictures {
                picture.draw(at: NSPoint(x: left, y: bottom + (bar.height - picture.size.height) / 2), from: .zero,
                             operation: .sourceOver, fraction: 1)
                left += picture.size.width + 28
            }
        }
        return rep
    }
}
