import Darwin
import Foundation

/// What Pigeon's window opens with when a button elsewhere asks for it: a message to begin, or one chat's mail. It
/// only fills the window in. Sending takes a click there, and Alexander's name Touch ID.
public struct ComposeRequest: Codable, Equatable, Sendable {
    /// The agent to tick, by the address that never changes.
    public var to: String?
    public var text: String?
    /// The text is a message that can go out as it is.
    public var isWhole = false
    public var asksReply: Bool?
    /// What the window says when no agent is ticked, and when one is.
    public var nobody: String?
    public var note: String?
    /// Shows this chat's mail alone: the inbox as agent-mail's store names it, and the chat's name.
    public var inboxID: String?
    public var inboxName: String?

    public init(to: String? = nil, text: String? = nil, isWhole: Bool = false, asksReply: Bool? = nil,
                nobody: String? = nil, note: String? = nil, inboxID: String? = nil, inboxName: String? = nil) {
        self.to = to
        self.text = text
        self.isWhole = isWhole
        self.asksReply = asksReply
        self.nobody = nobody
        self.note = note
        self.inboxID = inboxID
        self.inboxName = inboxName
    }
}

/// The one request that waits for the window, in a file that only its owner can read. A later one takes its place.
public struct ComposeRequestBox: Sendable {
    public let url: URL

    public init(folder: MailLinkFolder = MailLinkFolder()) {
        url = folder.url.appendingPathComponent("compose.json")
    }

    public func put(_ request: ComposeRequest) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let staging = url.deletingLastPathComponent().appendingPathComponent(".compose.\(UUID().uuidString)")
        let data = try JSONEncoder().encode(request)
        guard FileManager.default.createFile(atPath: staging.path, contents: data, attributes: [.posixPermissions: 0o600]),
              Darwin.rename(staging.path, url.path) == 0 else {
            Darwin.unlink(staging.path)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Hands the request over once. One that nobody took within a minute is old, and opens no window later.
    public func take(now: Date = Date()) -> ComposeRequest? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return nil }
        Darwin.unlink(url.path)
        guard let written = attributes[.modificationDate] as? Date, now.timeIntervalSince(written) < 60 else { return nil }
        return try? JSONDecoder().decode(ComposeRequest.self, from: data)
    }
}
