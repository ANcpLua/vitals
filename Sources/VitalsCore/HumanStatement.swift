import CryptoKit
import Foundation

/// What Alexander signs when a message leaves the Message agents window as **Me**: this text, these recipients,
/// this time. agent-mail builds the same bytes to check the signature (`statement` in `mail_human.py`), so a
/// changed text, another recipient or another time no longer fits it.
public struct HumanStatement: Sendable, Equatable {
    public static let version = "vitals-human-v1"
    public let at: String
    public let recipients: [String]
    private let digest: String

    /// Nil without a recipient, or with one that holds white space: a line break in a name would let one
    /// statement pass for another.
    public init?(text: String, recipients: [String], at date: Date) {
        let names = recipients.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
        guard !names.isEmpty, names.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) else { return nil }
        self.recipients = names
        at = date.formatted(.iso8601)
        digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var bytes: Data {
        Data(([Self.version, at, digest] + recipients).joined(separator: "\n").utf8)
    }

    /// The value of agent-mail's `--proof`: the signature and what it was made over, but for the text.
    public func proof(signature: Data) throws -> String {
        struct Proof: Encodable { let at: String, to: [String], sig: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(Proof(at: at, to: recipients, sig: signature.base64EncodedString())), as: UTF8.self)
    }
}
