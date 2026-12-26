import AppKit

/// Vitals' bundle declares no `LSUIElement`, so that an agent can operate the menu and the
/// panels the way a person does: Claude's computer use offers an app for approval only when
/// its `Info.plist` lacks that key (read in Claude.app and shown with a test app on 2026-12-09).
/// Every process that needs AppKit takes the accessory policy here instead. Launch Services
/// registers it as a regular app first, so the Dock shows it for about half a second.
@MainActor
enum AccessoryApplication {
    /// The observed object and its observation live as long as the process: an observation
    /// that outlives the `NSRunningApplication` it watches crashes when that object goes away.
    private static var policyWatch: (running: NSRunningApplication, observation: NSKeyValueObservation)?

    /// The shared application without a Dock icon or a menu bar of its own.
    @discardableResult
    static func shared() -> NSApplication {
        let application = NSApplication.shared
        if application.activationPolicy() != .accessory { application.setActivationPolicy(.accessory) }
        return application
    }

    /// The same for a check. Its windows are real and in their order, but fully transparent and out of the way of the
    /// mouse, and none of them takes the keyboard: the gate runs with every installation, while Alexander works at the
    /// Mac (2026-12-26). Only a command that ends in `-selftest` gets it, so the app itself cannot.
    /// - Parameter takesKeyboard: For the two checks that are about who has the keyboard. See ``keyboardTurn()``.
    static func sharedForChecks(takesKeyboard: Bool = false) {
        shared()
        guard CommandLine.arguments.dropFirst().first?.hasSuffix("-selftest") == true else { return }
        typealias Plain = @convention(c) (NSWindow, Selector) -> Void
        typealias WithSender = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
        let regardless = #selector(NSWindow.orderFrontRegardless), front = #selector(NSWindow.orderFront(_:))
        let keyAndFront = #selector(NSWindow.makeKeyAndOrderFront(_:)), key = #selector(NSWindow.makeKey)
        func original(_ selector: Selector) -> IMP { class_getMethodImplementation(NSWindow.self, selector)! }
        let (openRegardless, open, openWithKeyboard, takeKeyboard) = (original(regardless), original(front), original(keyAndFront), original(key))
        func hide(_ window: NSWindow) {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
        func replace(_ selector: Selector, _ block: Any) {
            method_setImplementation(class_getInstanceMethod(NSWindow.self, selector)!, imp_implementationWithBlock(block))
        }
        let showRegardless: @convention(block) (NSWindow) -> Void = { window in
            hide(window)
            unsafeBitCast(openRegardless, to: Plain.self)(window, regardless)
        }
        let show: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
            hide(window)
            unsafeBitCast(open, to: WithSender.self)(window, front, sender)
        }
        let showWithKeyboard: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
            hide(window)
            if takesKeyboard {
                unsafeBitCast(openWithKeyboard, to: WithSender.self)(window, keyAndFront, sender)
            } else {
                unsafeBitCast(openRegardless, to: Plain.self)(window, regardless)
            }
        }
        let makeKey: @convention(block) (NSWindow) -> Void = { window in
            if takesKeyboard { unsafeBitCast(takeKeyboard, to: Plain.self)(window, key) }
        }
        replace(regardless, showRegardless)
        replace(front, show)
        replace(keyAndFront, showWithKeyboard)
        replace(key, makeKey)
        guard takesKeyboard else { return }
        let center = NotificationCenter.default
        keyboardWatch = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { if keyboardSince == nil { keyboardSince = .now } }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    if let since = keyboardSince { keyboardHeld += since.duration(to: .now) }
                    keyboardSince = nil
                }
            },
        ]
    }

    private static var keyboardWatch: [any NSObjectProtocol] = []
    private static var keyboardSince: ContinuousClock.Instant?
    private static var keyboardHeld: Duration = .zero
    /// How long the windows of this check had the keyboard, for the gate's log.
    static var keyboardReport: String {
        let held = keyboardHeld + (keyboardSince.map { $0.duration(to: .now) } ?? .zero)
        return "\(held.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) with the keyboard"
    }

    /// Before a check takes the keyboard: waits until nobody has typed for 5 s, for a minute at most.
    static func keyboardTurn() {
        let end = Date().addingTimeInterval(60)
        while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 5, Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }

    /// Finder, Spotlight, `open` and computer use's `open_application` make a running app
    /// regular again, because the bundle says nothing else. Take the policy back each time.
    static func keepPolicy() {
        guard policyWatch == nil else { return }
        let running = NSRunningApplication.current
        let observation = running.observe(\.activationPolicy) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = shared() } }
        }
        policyWatch = (running, observation)
    }

    static func selftest() throws {
        let application = shared()
        guard application.activationPolicy() == .accessory else {
            throw CommandError.failure("The app did not take the accessory policy at start.")
        }
        keepPolicy()
        // Launch Services sets a reopened app to regular. The check leaves the accessory policy the
        // other way, which the same observer answers and which puts no tile in the Dock; a process
        // that ends right after a regular spell left its tile there (seen 2026-12-09).
        guard application.setActivationPolicy(.prohibited), application.activationPolicy() == .prohibited else {
            throw CommandError.failure("The check could not change the activation policy.")
        }
        let deadline = Date().addingTimeInterval(2)
        while application.activationPolicy() != .accessory, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard application.activationPolicy() == .accessory else {
            throw CommandError.failure("The app did not take the accessory policy back after it changed.")
        }
    }
}
