import Darwin
import Foundation
import VitalsCore

/// Keeps ``WebChatShadow`` in one file under `/tmp`.
///
/// `/tmp` outlives a restart of Vitals (an update by `./install.sh` restarts it) and is emptied
/// when the Mac restarts: on 2026-12-16 no entry of `/private/tmp` was older than the last boot.
/// That is the lifetime Alexander asked for, so what **×** hid and **+** added leaves no file in
/// the home folder.
public struct WebChatShadowStore: Sendable {
    public let url: URL

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    /// One file per user, readable by that user only.
    public static var defaultURL: URL {
        URL(fileURLWithPath: "/private/tmp/vitals-\(getuid())-webchats.json")
    }

    /// The shadow for `now`'s day; an absent or unreadable file is an empty one.
    public func load(now: Date = .now, calendar: Calendar = .current) -> WebChatShadow {
        let empty = WebChatShadow(day: WebChatShadow.day(of: now, calendar: calendar))
        guard let data = try? Data(contentsOf: url),
              let shadow = try? JSONDecoder.webChat.decode(WebChatShadow.self, from: data) else {
            return empty
        }
        return shadow.current(now, calendar: calendar)
    }

    /// Changes the stored shadow and writes it back by an atomic rename, with mode 0600.
    @discardableResult
    public func update(now: Date = .now, calendar: Calendar = .current,
                       _ change: (inout WebChatShadow) -> Void) throws -> WebChatShadow {
        var shadow = load(now: now, calendar: calendar)
        change(&shadow)
        let data = try JSONEncoder.webChat.encode(shadow)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown)
        }
        return shadow
    }
}

private extension JSONEncoder {
    static var webChat: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var webChat: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
