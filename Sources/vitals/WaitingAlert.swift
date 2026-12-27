import AppKit

/// How Vitals tells the person that an agent put a new checklist item in front of them.
/// One choice holds everything: off, a banner without sound, or a banner that also rings when the item is red.
enum WaitingAlert {
    static let key = "ChecklistWaitingAlert"
    static let knownKey = "ChecklistWaitingKnown"
    static let off = "off"
    static let silent = "silent"
    static let standard = "Hero"

    /// The system's alert sounds, read from disk so a later macOS brings its own.
    static let sounds: [String] = {
        let folder = URL(fileURLWithPath: "/System/Library/Sounds")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let names = files.filter { $0.pathExtension == "aiff" }.map { $0.deletingPathExtension().lastPathComponent }
        return names.isEmpty ? [standard] : names.sorted()
    }()

    static func choice(_ defaults: UserDefaults = .standard) -> String {
        let saved = defaults.string(forKey: key) ?? standard
        return saved == off || saved == silent || sounds.contains(saved) ? saved : standard
    }

    static func label(_ choice: String) -> String {
        switch choice {
        case off: "New items for you: no notification"
        case silent: "New items for you: banner, no sound"
        default: "New items for you: banner, and \(choice) when we are stuck"
        }
    }

    /// The sound the banner carries; nil for a silent banner or no notification.
    static func sound(_ choice: String) -> String? {
        choice == off || choice == silent ? nil : choice
    }

    /// Plays the chosen sound once while the person picks it. An announcement does not use this.
    static func preview(_ choice: String) {
        if let sound = sound(choice) { NSSound(named: NSSound.Name(sound))?.play() }
    }

    @MainActor
    static func announce(title: String, message: String, rings: Bool, defaults: UserDefaults = .standard) {
        let choice = choice(defaults)
        guard choice != off else { return }
        AppNotifications.shared.announce(title: title, message: message, sound: rings ? sound(choice) : nil, target: .waiting)
    }
}
