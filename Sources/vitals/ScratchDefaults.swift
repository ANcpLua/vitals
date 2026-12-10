import Foundation

/// Throwaway preferences for a check or a preview, kept as a plist in a temporary folder.
/// A named suite left an empty file in ~/Library/Preferences after `removePersistentDomain`
/// (385 had piled up by 2026-12-10), and deleting that file raced with cfprefsd, which wrote
/// it again afterwards. A suite named by a path writes to that path, so `remove()` takes the
/// folder and nothing reaches ~/Library/Preferences (measured on macOS 27.2).
struct ScratchDefaults {
    let defaults: UserDefaults
    private let directory: URL

    init?() {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "vitals-scratch-defaults-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil,
              let defaults = UserDefaults(suiteName: directory.appending(path: "defaults.plist").path) else {
            return nil
        }
        self.defaults = defaults
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
