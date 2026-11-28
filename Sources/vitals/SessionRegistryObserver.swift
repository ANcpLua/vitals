import Darwin
import Foundation

/// Directory events catch atomic replacement. File events catch in-place registry writes.
@MainActor
final class SessionRegistryObserver {
    private var sources: [URL: DispatchSourceFileSystemObject] = [:]

    func observe(directory: URL, pids: [Int32], changed: @escaping @MainActor @Sendable () -> Void) {
        let urls = Set([directory] + pids.map { directory.appendingPathComponent("\($0).json") })
        for url in sources.keys where !urls.contains(url) {
            sources.removeValue(forKey: url)?.cancel()
        }
        for url in urls where sources[url] == nil {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main
            )
            sources[url] = source
            source.setRegistrationHandler { MainActor.assumeIsolated { changed() } }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let current = self.sources[url], Int32(current.handle) == fd else { return }
                    if !current.data.intersection([.rename, .delete, .revoke]).isEmpty {
                        self.sources.removeValue(forKey: url)?.cancel()
                    }
                    changed()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
        }
    }
}
