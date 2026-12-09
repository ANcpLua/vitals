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
