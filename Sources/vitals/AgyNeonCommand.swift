import Foundation
import VitalsCore
import VitalsKernel

/// Queries whether a local Antigravity (`agy`) conversation is currently running an admitted model
/// (Gemini Neon or Gemini Helium).
///
/// Prints one JSON line to stdout:
/// `{"allowed":true|false,"conversation":"<uuid>","helium":true|false,"model":"<raw-or-null>","neon":true|false}`
/// Exit codes: `0` when identified and Neon or Helium, `1` when disallowed or unknown, `2` on invalid arguments.
enum AgyNeonCommand {
    struct Output: Encodable, Equatable {
        let conversation: String
        let model: String?
        let neon: Bool
        let helium: Bool
        let allowed: Bool

        private enum CodingKeys: String, CodingKey {
            case conversation, model, neon, helium, allowed
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(conversation, forKey: .conversation)
            try container.encode(model, forKey: .model)
            try container.encode(neon, forKey: .neon)
            try container.encode(helium, forKey: .helium)
            try container.encode(allowed, forKey: .allowed)
        }
    }

    static func evaluate(
        conversationID: String,
        hookModel: String? = nil,
        cliModel: String? = nil,
        home: GeminiHome = GeminiHome()
    ) -> (output: Output, exitCode: Int32)? {
        guard let uuid = UUID(uuidString: conversationID) else { return nil }
        let canonical = uuid.uuidString.lowercased()
        let model = GeminiSessionStore.antigravityModel(
            for: canonical,
            hookModel: hookModel,
            cliModel: cliModel,
            home: home
        )
        let isNeon = model != nil && GeminiSessionParser.isNeonModel(model)
        let isHelium = model != nil && GeminiSessionParser.isHeliumModel(model)
        let allowed = isNeon || isHelium
        return (Output(conversation: canonical, model: model, neon: isNeon, helium: isHelium, allowed: allowed), allowed ? 0 : 1)
    }

    private static func validModelFlagValue(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("-") ? nil : trimmed
    }

    static func run(_ args: [String], home: GeminiHome = GeminiHome()) -> Int32 {
        let usage = "usage: vitals agy-is-neon <conversation-uuid> [--hook-model <model>] [--cli-model <model>]"
        var conversationID: String?
        var hookModel: String?
        var cliModel: String?
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--hook-model" {
                guard hookModel == nil, i + 1 < args.count,
                      let value = validModelFlagValue(args[i + 1]) else {
                    Printer.err(usage)
                    return 2
                }
                hookModel = value
                i += 2
            } else if arg.hasPrefix("--hook-model=") {
                guard hookModel == nil,
                      let value = validModelFlagValue(String(arg.dropFirst("--hook-model=".count))) else {
                    Printer.err(usage)
                    return 2
                }
                hookModel = value
                i += 1
            } else if arg == "--cli-model" {
                guard cliModel == nil, i + 1 < args.count,
                      let value = validModelFlagValue(args[i + 1]) else {
                    Printer.err(usage)
                    return 2
                }
                cliModel = value
                i += 2
            } else if arg.hasPrefix("--cli-model=") {
                guard cliModel == nil,
                      let value = validModelFlagValue(String(arg.dropFirst("--cli-model=".count))) else {
                    Printer.err(usage)
                    return 2
                }
                cliModel = value
                i += 1
            } else if arg.hasPrefix("-") || conversationID != nil {
                Printer.err(usage)
                return 2
            } else {
                conversationID = arg
                i += 1
            }
        }
        guard let cid = conversationID,
              let result = evaluate(conversationID: cid, hookModel: hookModel, cliModel: cliModel, home: home) else {
            Printer.err(usage)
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
