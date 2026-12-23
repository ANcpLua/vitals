import Foundation
import VitalsCore

// Files other programs write, changed at random: a session file cut off mid-record, a transcript line with a
// number nobody meant. Swift ends the process on an overflow or a bad index, and launchd would start Vitals into
// the same file again, so each parser has to come back from any input. Beyond that, reading a transcript in pieces
// gives what reading it whole gives, and the hand-written timestamp parser agrees with Foundation's.
//
// The seed is fixed. A trap prints no message of ours, so the input it stopped at stays in the file named here.

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let current = FileManager.default.temporaryDirectory.appending(path: "vitals-parser-fuzz-current")
private let numbers = ["-1", "0", "9223372036854775807", "-9223372036854775808", "1e300", "0.5", "true", "null", "\"7\""]

private func changed(_ seed: [UInt8], _ random: inout SplitMix) -> [UInt8] {
    var bytes = seed
    for _ in 0..<Int.random(in: 1...4, using: &random) where !bytes.isEmpty {
        let at = Int.random(in: 0..<bytes.count, using: &random)
        switch Int.random(in: 0..<6, using: &random) {
        case 0: bytes[at] = UInt8.random(in: 0...255, using: &random)
        case 1: bytes.removeSubrange(at..<min(bytes.count, at + Int.random(in: 1...8, using: &random)))
        case 2: bytes.insert(contentsOf: bytes[at..<min(bytes.count, at + 16)], at: at)
        case 3: bytes.removeSubrange(at...)
        case 4: for i in at..<min(bytes.count, at + 4) { bytes[i] = i == min(bytes.count, at + 4) - 1 ? 0x80 : 0 } // Int32.min
        default: for i in at..<min(bytes.count, at + 4) { bytes[i] = 0xFF }
        }
    }
    return bytes
}

/// A transcript of steps in random order, some with a number no step has.
private func transcript(_ random: inout SplitMix) -> [String] {
    (0..<Int.random(in: 1...8, using: &random)).map { _ in
        func number(_ usual: Int) -> String { Int.random(in: 0..<4, using: &random) == 0 ? numbers.randomElement(using: &random)! : String(usual) }
        let minute = Int.random(in: 10...59, using: &random)
        return switch Int.random(in: 0..<6, using: &random) {
        case 0: #"{"type":"USER_INPUT","created_at":"2026-12-04T09:\#(minute):00Z"}"#
        case 1: #"{"type":"SYSTEM_MESSAGE","status":"RUNNING"}"#
        case 2: #"{"type":"GENERIC","status":"ERROR","created_at":"2026-12-04 09:\#(minute):00.5+00:00"}"#
        case 3: #"{"type":"PLANNER_RESPONSE","tool_calls":[{}],"input_tokens":\#(number(40_000)),"cache_read_tokens":\#(number(0))}"#
        case 4: #"{"type":"PLANNER_RESPONSE","content":"Soll ich?","model":"m","created_at":"2026-12-04T09:\#(minute):00Z","input_tokens":\#(number(900)),"cache_read_tokens":\#(number(70_000))}"#
        default: #"{"type":"PLANNER_RESPONSE","content":"#
        }
    }
}

func runParserFuzzChecks(sessionFile: Data) {
    var random = SplitMix(state: 20_261_223)
    let now = GeminiSessionParser.parseTimestamp("2026-12-04T10:00:00Z")!

    var read = 0
    for _ in 0..<10_000 {
        let input = Data(changed(Array(sessionFile), &random))
        try? input.write(to: current)
        read += (ChromiumSessionParser.parseTabs(input)?.isEmpty == false) ? 1 : 0
    }
    guard read > 3_000 else { fail("only \(read) of 10000 changed session files still had a tab, so the parser was hardly tried") }

    var priced = 0
    for _ in 0..<2_000 {
        let lines = transcript(&random)
        try? Data(lines.joined(separator: "\n").utf8).write(to: current)
        let whole = GeminiSessionParser.parseAgyTranscript(lines.joined(separator: "\n"), now: now)
        var pieces = GeminiSessionParser.ParsedAgyTranscript.empty
        let cut = Int.random(in: 0...lines.count, using: &random)
        pieces.append(lines[..<cut].joined(separator: "\n"))
        pieces.append(lines[cut...].joined(separator: "\n"))
        guard pieces.facts(now: now) == whole else {
            fail("a transcript read in two pieces (after line \(cut)) differs:\n\(pieces.facts(now: now))\n\(whole)\n\(lines.joined(separator: "\n"))")
        }
        priced += whole.cache == nil ? 0 : 1
    }
    guard priced > 500 else { fail("only \(priced) of 2000 transcripts had a token count") }

    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    var dated = 0
    for _ in 0..<2_000 {
        var characters = Array("2024-02-29T23:59:58+05:30")
        for _ in 0..<Int.random(in: 1...3, using: &random) {
            characters[Int.random(in: 0..<characters.count, using: &random)] = "0123456789:+-tZ ".randomElement(using: &random)!
        }
        let input = String(characters)
        // Before 1583 Foundation counts in the Julian calendar.
        guard input >= "1583", let ours = GeminiSessionParser.parseTimestamp(input) else { continue }
        dated += 1
        guard let theirs = formatter.date(from: input.replacingOccurrences(of: " ", with: "T").uppercased()) else { continue }
        guard ours == theirs else { fail("timestamp \(input): \(ours), Foundation says \(theirs)") }
    }
    guard dated > 100 else { fail("only \(dated) changed timestamps still were one") }
    try? FileManager.default.removeItem(at: current)
    print("ok    parsers: 10000 session files, 2000 transcripts and \(dated) timestamps changed at random, none ends the app")
}
