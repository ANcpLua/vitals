import Darwin
import Foundation
import VitalsCore

/// How the link to the relay stands. The program that holds the link writes it, and whoever shows it reads it.
public struct MailLinkState: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case off, connecting, connected
        case notSetUp = "not_set_up"
    }

    public var phase: Phase
    /// Since when it is connected.
    public var since: Date?
    /// Whether the relay takes back mail that a web chat has not read.
    public var takesRetract: Bool
    /// Instruction files that the web chats do not get, one sentence each.
    public var problems: [String]
    /// The program that holds the link, so that others hear of its end.
    public var pid: Int32

    public init(phase: Phase, since: Date? = nil, takesRetract: Bool = false, problems: [String] = [], pid: Int32 = getpid()) {
        self.phase = phase
        self.since = since
        self.takesRetract = takesRetract
        self.problems = problems
        self.pid = pid
    }
}

/// What the menu says about the link. Nil stands for a program that does not run.
extension Optional where Wrapped == MailLinkState {
    public var relayLink: LauncherStatus.RelayLink {
        switch self?.phase {
        case .off: .off
        case .connecting: .connecting
        case .connected: .connected
        case .notSetUp: .notSetUp
        case nil: .notRunning
        }
    }

    public var label: String {
        switch self?.phase {
        case .off: return "Off"
        case .connecting: return "Connecting"
        case .connected:
            guard let since = self?.since else { return "Connected" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm"
            return "Connected since \(formatter.string(from: since))"
        case .notSetUp: return "Not set up"
        case nil: return "Not running"
        }
    }
}

/// Follows the link's state, also when its program ends without a last word.
@MainActor
public final class MailLinkWatch {
    public private(set) var state: MailLinkState?
    private let folder: MailLinkFolder
    private let changed: @MainActor () -> Void
    private var file: FileWatch?
    private var end: DispatchSourceProcess?

    public init(_ folder: MailLinkFolder, changed: @escaping @MainActor () -> Void) {
        self.folder = folder
        self.changed = changed
        file = FileWatch(folder.stateFile) { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        state = folder.state()
        followEnd()
    }

    deinit { end?.cancel() }

    public func refresh() {
        let now = folder.state()
        guard now != state else { return }
        state = now
        followEnd()
        changed()
    }

    private func followEnd() {
        guard end.map({ Int32($0.handle) }) != state?.pid else { return }
        end?.cancel()
        end = state.map { state in
            let source = DispatchSource.makeProcessSource(identifier: state.pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
            source.resume()
            return source
        }
    }
}

/// Where the link to the relay and the apps that show it meet: a folder with the state, the switch and the lock.
/// The link runs on its own, so nobody has to ask it anything, and it goes on when an app ends.
public struct MailLinkFolder: Sendable {
    public let url: URL

    public init(url: URL = MailLinkFolder.defaultURL()) {
        self.url = url
    }

    public static func defaultURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Pigeon")
    }

    /// While this file is there, the link is switched on.
    public var switchFile: URL { url.appendingPathComponent("on") }
    public var stateFile: URL { url.appendingPathComponent("state.json") }
    private var lockFile: URL { url.appendingPathComponent("running.lock") }

    public var isOn: Bool { FileManager.default.fileExists(atPath: switchFile.path) }

    public func set(on: Bool) throws {
        try prepare()
        if on {
            guard FileManager.default.createFile(atPath: switchFile.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } else if isOn {
            try FileManager.default.removeItem(at: switchFile)
        }
    }

    /// Nil when no program holds the link: a state that it left behind says nothing any more.
    public func state() -> MailLinkState? {
        guard isHeld, let data = try? Data(contentsOf: stateFile) else { return nil }
        return try? JSONDecoder().decode(MailLinkState.self, from: data)
    }

    public func save(_ state: MailLinkState) throws {
        try prepare()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(state).write(to: stateFile, options: .atomic)
    }

    /// Takes the place of the one link, or returns nil when another program has it. The system frees it when the
    /// program ends, however that happens. With `waiting` it blocks until the place is free.
    public func hold(waiting: Bool = false) throws -> FileHandle? {
        try prepare()
        let fd = open(lockFile.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        while waiting {
            if flock(fd, LOCK_EX) == 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        // Somebody who looks whether it is held has the lock for that moment.
        for _ in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
            usleep(50_000)
        }
        close(fd)
        return nil
    }

    private var isHeld: Bool {
        let fd = open(lockFile.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}
