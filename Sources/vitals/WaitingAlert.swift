import AppKit

/// How Vitals tells the person that an agent put a new checklist item in front of them.
/// One choice holds everything: off, a banner without sound, or a banner with a named sound.
enum WaitingAlert {
    static let key = "ChecklistWaitingAlert"
    static let knownKey = "ChecklistWaitingKnown"
    static let off = "off"
    static let silent = "silent"
    static let standard = "Glass"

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
        default: "New items for you: banner and \(choice)"
        }
    }

    static func play(_ choice: String) {
        guard choice != off, choice != silent else { return }
        NSSound(named: NSSound.Name(choice))?.play()
    }

    static func announce(title: String, message: String, defaults: UserDefaults = .standard) {
        let choice = choice(defaults)
        guard choice != off else { return }
        play(choice)
        Notifier.deliverWaiting(title: title, message: message)
    }
}
