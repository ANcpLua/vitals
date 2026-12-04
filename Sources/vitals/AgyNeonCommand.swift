import Foundation
import VitalsCore
import VitalsKernel

/// Queries whether a local Antigravity (`agy`) conversation is currently running a Neon model (A16).
///
/// Prints one JSON line to stdout:
/// `{"conversation":"<uuid>","model":"<raw-or-null>","neon":true|false}`
/// Exit codes: `0` when identified and Neon, `1` when non-Neon or unknown, `2` on invalid arguments.
enum AgyNeonCommand {
    struct Output: Encodable, Equatable {
        let conversation: String
        let model: String?
        let neon: Bool

        private enum CodingKeys: String, CodingKey {
            case conversation, model, neon
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(conversation, forKey: .conversation)
            try container.encode(model, forKey: .model)
            try container.encode(neon, forKey: .neon)
        }
    }

    static func evaluate(conversationID: String, home: GeminiHome = GeminiHome()) -> (output: Output, exitCode: Int32)? {
        guard let uuid = UUID(uuidString: conversationID) else { return nil }
        let canonical = uuid.uuidString.lowercased()
        let model = GeminiSessionStore.antigravityModel(for: canonical, home: home)
        let isNeon = model != nil && GeminiSessionParser.isNeonModel(model)
        return (Output(conversation: canonical, model: model, neon: isNeon), isNeon ? 0 : 1)
    }

    static func run(_ args: [String], home: GeminiHome = GeminiHome()) -> Int32 {
        guard args.count == 1, let result = evaluate(conversationID: args[0], home: home) else {
            Printer.err("usage: vitals agy-is-neon <conversation-uuid>")
            return 2
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(result.output) else {
            Printer.err("vitals agy-is-neon: could not encode output")
            return 1
        }
        data.append(0x0A)
        try? FileHandle.standardOutput.write(contentsOf: data)
        return result.exitCode
    }
}
