import AppKit
import VitalsCore

extension ClipboardMonitor {
    /// The launcher button for the clipboard history. Its state says first what stops the
    /// history: a store error, or macOS asking before Vitals may read the pasteboard.
    func slice(hotkey: @escaping @MainActor () -> String?, open: @escaping @MainActor () -> Void) -> LauncherSlice {
        LauncherSlice(id: "clipboard") { [weak self] in
            guard let self else { return nil }
            return LauncherEntry(id: "clipboard", name: "Clipboard", caption: "Clipboard", face: .symbol("doc.on.clipboard.fill"),
                                 status: .clipboard(self.summary, hotkey: hotkey(), access: self.access,
                                                    error: self.lastError, testHistory: self.isTestHistory),
                                 open: open)
        }
    }
}
