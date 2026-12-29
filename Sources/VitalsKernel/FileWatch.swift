import Darwin
import Foundation

/// Says when one file changes, also when it is replaced or comes and goes. It watches the file's folder and looks
/// whether the file is another one, so what else happens there costs one `stat`.
public final class FileWatch {
    private let source: DispatchSourceFileSystemObject

    public init?(_ file: URL, on queue: DispatchQueue = .main, changed: @escaping @Sendable () -> Void) {
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
        let path = file.path
        var seen = Self.signature(path)
        source.setEventHandler {
            let now = Self.signature(path)
            guard now != seen else { return }
            seen = now
            changed()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }

    private static func signature(_ path: String) -> [Int64] {
        var info = stat()
        guard stat(path, &info) == 0 else { return [] }
        return [Int64(info.st_ino), info.st_size, Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
    }
}
