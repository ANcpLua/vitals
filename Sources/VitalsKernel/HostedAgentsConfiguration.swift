import Darwin
import Foundation
import VitalsCore

/// Where the relay is and the token of the link to it. The token stands in a file that only Alexander can read.
public struct HostedAgentsConfiguration: Equatable, Sendable {
    public static let defaultEndpoint = "wss://agents.otel.cc/link"
    public static let keyName = "Agents Relay Link Token"
    public static let passphraseKeyName = "Agents Relay owner passphrase"

    public let url: URL
    public let token: String

    public init(url: URL, token: String) {
        self.url = url
        self.token = token
    }

    public static func load(endpoint: String?,
                            registry: URL = KeyRegisterStore.url()) -> Self? {
        guard let parsed = URLComponents(string: endpoint ?? defaultEndpoint), let url = parsed.url,
              let host = parsed.host?.lowercased(), !host.isEmpty, parsed.path == "/link",
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.scheme == "wss" || (parsed.scheme == "ws" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)),
              let token = fileSecret(named: keyName, registry: registry) else { return nil }
        return Self(url: url, token: token)
    }

    /// What the registry says about the link. Another program may be writing it, or it holds a mistake somewhere: that
    /// is no word about the link, and one that stands goes on.
    public enum Setup: Equatable, Sendable {
        case ready(HostedAgentsConfiguration)
        case missing
        case unreadable
    }

    public static func setup(endpoint: String?, registry: URL = KeyRegisterStore.url()) -> Setup {
        if case .failure = KeyRegisterStore.load(from: registry) { return .unreadable }
        return load(endpoint: endpoint, registry: registry).map(Setup.ready) ?? .missing
    }

    /// The relay login passphrase, read only when the owner clicks Copy relay passphrase.
    public static func ownerPassphrase(registry: URL = KeyRegisterStore.url()) -> String? {
        fileSecret(named: passphraseKeyName, registry: registry)
    }

    private static func fileSecret(named name: String, registry: URL) -> String? {
        guard case .success(let register?) = KeyRegisterStore.load(from: registry),
              case .file(let path)? = register.keys.first(where: { $0.name == name })?.storage else { return nil }
        return readToken(path: (path as NSString).expandingTildeInPath)
    }

    private static func readToken(path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0, info.st_size <= 4096,
              let data = try? file.read(upToCount: 4097), data.count <= 4096,
              let contents = String(data: data, encoding: .utf8) else { return nil }
        let token = contents.trimmingCharacters(in: .newlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return token
    }
}
