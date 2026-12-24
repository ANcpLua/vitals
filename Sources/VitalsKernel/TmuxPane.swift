import Darwin
import Foundation

/// The tmux pane an agent runs in: the one way to give a prompt to an agent that is not in the mail
/// roster. Mail cannot wake it, because it runs without agent-mail's hooks.
///
/// `TMUX` and `TMUX_PANE` are handed on to everything a pane starts, so they do not say who reads the
/// pane now. That is asked right before typing.
public struct TmuxPane: Equatable, Sendable {
    public let socket: String
    public let server: Int32
    public let pane: String

    /// Why nothing was typed.
    public enum Refusal: String, Error, Sendable {
        case unreachable = "Its terminal is not to be found"
        case notInFront = "Another program has its terminal"
        case scrolledBack = "Its terminal is scrolled back"
        case noPrompt = "It shows no empty input line"
        case changed = "It no longer waits there"
        case notTaken = "Its terminal did not take the Return"
    }

    public static func of(_ pid: Int32) -> TmuxPane? {
        TmuxPane(environment: ProcessArguments.environment(pid, ["TMUX", "TMUX_PANE"]))
    }

    /// `TMUX` is `socket,server pid,session`, `TMUX_PANE` is `%number`.
    package init?(environment: [String: String]) {
        guard let parts = environment["TMUX"]?.split(separator: ",", omittingEmptySubsequences: false), parts.count == 3, parts[0].hasPrefix("/"),
              let server = Int32(parts[1]),
              let pane = environment["TMUX_PANE"], pane.hasPrefix("%"), pane.dropFirst().allSatisfy(\.isNumber), pane.count > 1 else { return nil }
        socket = String(parts[0])
        self.server = server
        self.pane = pane
    }

    /// Whether the agent itself reads what is typed into a terminal: its input is that terminal, and its process
    /// group is in front there. That leaves out an agent stopped with Ctrl-Z, and one that another agent started
    /// and feeds through a pipe or in a terminal of its own.
    package static func reads(_ pid: Int32, tty: String) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var device = stat()
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, stat(tty, &device) == 0, device.st_mode & S_IFMT == S_IFCHR else { return false }
        var input = vnode_fdinfowithpath()
        let length = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        guard proc_pidfdinfo(pid, STDIN_FILENO, PROC_PIDFDVNODEPATHINFO, &input, length) == length else { return false }
        return info.kp_eproc.e_tdev == device.st_rdev && input.pvip.vip_vi.vi_stat.vst_rdev == UInt32(bitPattern: device.st_rdev)
            && info.kp_eproc.e_pgid == info.kp_eproc.e_tpgid
    }

    /// What stands in the agent's input line, `❯` at the end of the screen, without the pale suggestion. Nil when
    /// there is no such line or the draft goes on below it.
    package static func input(_ screen: String) -> String? {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.lastIndex(where: { plain($0).hasPrefix("❯") }), lines.indices.contains(index + 1),
              plain(lines[index + 1]).hasPrefix("──") else { return nil }
        return plain(lines[index].replacing(/\u{1B}\[2m.*?(\u{1B}\[(0|22)?m|$)/, with: "")[...]).dropFirst().trimmingCharacters(in: .whitespaces)
    }

    private static func plain(_ text: Substring) -> String {
        text.replacing(/\u{1B}\[[0-9;]*m/, with: "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│|")))
    }

    /// Types one line into the agent's input and presses Return.
    /// - Parameter isReady: Asked before the text and again before the Return: whether the agent still waits for a
    ///   prompt.
    public func submit(_ line: String, to pid: Int32, tmux: URL? = nil, isReady: () -> Bool) -> Refusal? {
        let known = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        guard let program = tmux ?? known.first(where: FileManager.default.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:)),
              !line.isEmpty, !line.contains(where: \.isNewline) else { return .unreachable }
        func run(_ arguments: [String]) -> String? {
            let task = Process()
            let output = Pipe()
            task.executableURL = program
            task.arguments = ["-S", socket] + arguments
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            guard (try? task.run()) != nil else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return task.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }
        func screen() -> String { run(["capture-pane", "-p", "-e", "-t", pane]) ?? "" }
        func refusal() -> Refusal? {
            let facts = (run(["display-message", "-p", "-t", pane, "#{pid} #{pane_in_mode} #{pane_synchronized} #{pane_tty}"]) ?? "")
                .split(whereSeparator: \.isWhitespace)
            guard facts.count == 4, Int32(facts[0]) == server else { return .unreachable }
            // Synchronized panes all get what one of them gets.
            guard facts[2] == "0", Self.reads(pid, tty: String(facts[3])) else { return .notInFront }
            guard facts[1] == "0" else { return .scrolledBack }
            return isReady() ? nil : .changed
        }
        if let refusal = refusal() { return refusal }
        guard Self.input(screen())?.isEmpty == true else { return .noPrompt }
        // The text and the key go apart: a terminal program takes a Return in one paste as a new line.
        guard run(["send-keys", "-t", pane, "-l", line]) != nil else { return .unreachable }
        // Right after its start and on a busy Mac an agent misses a Return, so its input line tells whether it took it.
        for _ in 0..<3 {
            usleep(500_000)
            if let refusal = refusal() {
                // Leave no text behind that the next Return would send.
                if refusal == .scrolledBack { _ = run(["send-keys", "-t", pane, "-X", "cancel"]) }
                if refusal == .scrolledBack || refusal == .changed { _ = run(["send-keys", "-t", pane, "C-u"]) }
                return refusal
            }
            guard run(["send-keys", "-t", pane, "Enter"]) != nil else { return .unreachable }
            usleep(500_000)
            if Self.input(screen())?.hasPrefix(line.prefix(12)) != true { return nil }
        }
        _ = run(["send-keys", "-t", pane, "C-u"])
        return .notTaken
    }
}
