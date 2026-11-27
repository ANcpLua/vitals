import Foundation

public struct DotfilesCheck: Sendable {
    public let title: String
    public let detail: String
    public let passed: Bool

    public var line: String { "\(title): \(detail)" }
}

/// Each request checks the deployed files, the checkout's Brewfile, and the actual upstream.
public enum DotfilesStatus {
    public static func read() -> [DotfilesCheck] {
        let commands = Commands()
        let deployed = commands.chezmoi(["verify"])
        let deployment = DotfilesCheck(title: "Deployed files",
            detail: deployed.description(success: "In sync", failure: "Verify failed", program: "chezmoi"),
            passed: deployed.succeeded)

        guard let source = commands.chezmoi(["source-path"], capture: true).value,
              source.hasPrefix("/") else {
            return [deployment, DotfilesCheck(title: "Brewfile", detail: "Source directory unavailable", passed: false),
                    DotfilesCheck(title: "Source checkout", detail: "Source directory unavailable", passed: false)]
        }
        // .chezmoiroot can put the managed files in a subdirectory below the Brewfile.
        let root = commands.git(source, ["rev-parse", "--show-toplevel"]).value
        let brewfile = URL(fileURLWithPath: root ?? source).appendingPathComponent("Brewfile").path
        let bundle: DotfilesCheck
        if FileManager.default.fileExists(atPath: brewfile) {
            let check = commands.brew(["bundle", "check", "--no-upgrade", "--file", brewfile])
            bundle = DotfilesCheck(title: "Brewfile",
                detail: check.description(success: "Dependencies installed", failure: "Bundle check failed", program: "brew"),
                passed: check.succeeded)
        } else {
            bundle = DotfilesCheck(title: "Brewfile", detail: "Brewfile missing", passed: false)
        }
        let checkout = root.map { sourceCheck(root: $0, commands: commands) }
            ?? DotfilesCheck(title: "Source checkout", detail: "Git checkout unavailable", passed: false)
        return [deployment, bundle, checkout]
    }

    private static func sourceCheck(root: String, commands: Commands) -> DotfilesCheck {
        let worktree = commands.git(root, ["status", "--porcelain=v1", "-z", "--untracked-files=normal"])
        guard case let .exited(0, changes) = worktree else {
            return DotfilesCheck(title: "Source checkout", detail: "Cannot read working tree", passed: false)
        }
        let upstream = compareUpstream(root: root, commands: commands)
        let clean = changes.isEmpty
        let detail = if upstream.passed {
            clean ? "Clean and pushed" : "Uncommitted changes, HEAD is pushed"
        } else {
            clean ? upstream.detail : "Uncommitted changes, \(upstream.detail)"
        }
        return DotfilesCheck(title: "Source checkout", detail: detail, passed: clean && upstream.passed)
    }

    private static func compareUpstream(root: String, commands: Commands) -> (detail: String, passed: Bool) {
        let current = commands.git(root, ["symbolic-ref", "--quiet", "HEAD"])
        if case .exited(1, _) = current { return ("Detached HEAD", false) }
        guard let branch = current.value else { return ("Cannot read current branch", false) }
        guard let head = commands.git(root, ["rev-parse", "--verify", "HEAD"]).value else {
            return ("No local commit", false)
        }
        let tracking = commands.git(root, ["for-each-ref", "--format=%(upstream:remotename)%00%(upstream:remoteref)", branch])
        guard let upstream = tracking.value else { return ("Cannot read upstream configuration", false) }
        let fields = upstream.components(separatedBy: "\0")
        guard fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty else {
            return ("No upstream", false)
        }
        let remote = fields[0], ref = fields[1]
        guard remote != "." else { return ("Tracks a local branch", false) }
        // Query the server directly. A remote-tracking ref can still match HEAD after a
        // remote change, and fetching here would modify the checkout during a status check.
        let advertised = commands.git(root, ["ls-remote", "--exit-code", "--refs", "--", remote, ref])
        switch advertised {
        case .timedOut: return ("Upstream check timed out", false)
        case .exited(2, _): return ("Upstream branch missing", false)
        default: break
        }
        guard let entries = advertised.value else { return ("Cannot reach upstream", false) }
        let remoteHead = entries.split(separator: "\n").compactMap { entry -> Substring? in
            let columns = entry.split(separator: "\t", maxSplits: 1)
            return columns.count == 2 && columns[1] == ref ? columns[0] : nil
        }.first
        guard let remoteHead else { return ("Upstream branch missing", false) }
        if remoteHead == head { return ("HEAD is pushed", true) }
        // Counts need the fetched upstream's full commit history. In a partial clone,
        // merely looking up an unfetched commit can start a fetch on older Git versions.
        let history = commands.git(root, ["rev-parse", "--is-shallow-repository", "@{upstream}"]).value
        guard history == "false\n\(remoteHead)" else { return ("Remote differs", false) }
        let difference = commands.git(root, ["rev-list", "--left-right", "--count", "\(head)...\(remoteHead)", "--"])
        let counts = difference.value?.split(whereSeparator: \.isWhitespace)
        guard let counts, counts.count == 2, let ahead = Int(counts[0]), let behind = Int(counts[1]) else {
            return ("Remote differs", false)
        }
        let detail = [ahead > 0 ? "\(ahead) ahead" : nil, behind > 0 ? "\(behind) behind" : nil]
            .compactMap { $0 }.joined(separator: ", ")
        return (detail.isEmpty ? "Remote differs" : detail, false)
    }
}

private struct Commands {
    let environment: [String: String]
    let searchPath: [String]

    init() {
        var env = ProcessInfo.processInfo.environment
        // The LaunchAgent usually inherits only the system path.
        let defaults = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let supplied = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        searchPath = supplied + defaults.filter { !supplied.contains($0) }
        env["PATH"] = searchPath.joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        // A CLI launched from a Git hook inherits the caller's index, worktree and object store.
        for name in ["GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_IMPLICIT_WORK_TREE", "GIT_INDEX_FILE",
                     "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_GRAFT_FILE", "GIT_SHALLOW_FILE",
                     "GIT_REPLACE_REF_BASE", "GIT_PREFIX"] {
            env.removeValue(forKey: name)
        }
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GCM_INTERACTIVE"] = "Never"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        environment = env
    }

    func chezmoi(_ arguments: [String], capture: Bool = false) -> DotfilesCommandResult {
        run("chezmoi", arguments, capture: capture)
    }

    func brew(_ arguments: [String]) -> DotfilesCommandResult {
        run("brew", arguments, capture: false)
    }

    func git(_ root: String, _ arguments: [String]) -> DotfilesCommandResult {
        run("git", ["-C", root] + arguments, capture: true)
    }

    private func run(_ name: String, _ arguments: [String], capture: Bool) -> DotfilesCommandResult {
        for directory in searchPath where directory.hasPrefix("/") {
            let executable = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: executable.path) {
                return DotfilesCommand.run(executable, arguments, environment: environment, captureOutput: capture)
            }
        }
        return .unavailable
    }
}

private extension DotfilesCommandResult {
    var succeeded: Bool {
        if case .exited(0, _) = self { return true }
        return false
    }

    var value: String? {
        guard case let .exited(0, output) = self else { return nil }
        return output.trimmingCharacters(in: .newlines)
    }

    func description(success: String, failure: String, program: String) -> String {
        switch self {
        case .exited(0, _): success
        case let .exited(code, _): "\(failure) (exit \(code))"
        case .timedOut: "\(program) timed out"
        case .unavailable: "\(program) unavailable"
        }
    }
}
