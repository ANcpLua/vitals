/// What a row in the System window is called.
///
/// Everything started in a terminal tab hangs under the tab's shell, because `login` above the
/// shell belongs to root and cannot be read. Named after its topmost process, a busy Claude Code
/// session read "zsh ×35" (2026-12-24), and nothing in the row said which one. Such a row carries
/// the name of what the shell runs and the folder it runs in.
extension ProcessGroup {
    /// Processes that only hold others: the shells and tmux.
    private static let hosts: Set<String> = ["zsh", "bash", "sh", "fish", "tmux"]
    /// Agents run without a terminal too, detached or after their tab was closed.
    private static let agents: Set<String> = ["claude", "agy"]

    /// Processes from the root down through shells and tmux for as long as each runs exactly one
    /// child. Ends at `program`.
    public var hostChain: [ProcessView] {
        var chain = [root]
        var seen: Set<Int32> = [root.pid]
        while let current = chain.last, Self.hosts.contains(current.name) {
            let children = members.filter { $0.ppid == current.pid && !seen.contains($0.pid) }
            guard children.count == 1 else { break }
            seen.insert(children[0].pid)
            chain.append(children[0])
        }
        return chain
    }

    /// The process the row is named after: down from the root through shells and tmux, as long as
    /// each runs exactly one thing. A shell with several jobs keeps its own name.
    public var program: ProcessView {
        hostChain.last ?? root
    }

    /// The process whose folder tells this row from its neighbours. Nil for an app or daemon, which
    /// runs in "/" or its container, and for a tmux server with several panes, whose folder is only
    /// where it was started.
    public var folderProcess: ProcessView? {
        guard Self.hosts.contains(root.name) || Self.agents.contains(root.name) else { return nil }
        let named = program
        return named.name == "tmux" ? nil : named
    }

    /// - Parameter folder: The working directory of `folderProcess`, nil when it cannot be read.
    public func title(folder: String?, home: String) -> String {
        guard folderProcess != nil, let folder, let place = Self.lastComponent(of: folder, home: home) else {
            return program.name
        }
        return "\(program.name) · \(place)"
    }

    /// Shortens `home` to `~` for display in tooltips while leaving sibling paths like `/Users/example2` untouched.
    public static func displayPath(_ folder: String, home: String) -> String? {
        let trimmedFolder = trimTrailingSlashes(folder)
        guard !trimmedFolder.isEmpty else { return nil }
        let trimmedHome = trimTrailingSlashes(home)
        let raw: String
        if !trimmedHome.isEmpty, trimmedFolder == trimmedHome {
            raw = "~"
        } else if !trimmedHome.isEmpty, trimmedFolder.hasPrefix(trimmedHome),
                  trimmedFolder.dropFirst(trimmedHome.count).first == "/" {
            raw = "~\(trimmedFolder.dropFirst(trimmedHome.count))"
        } else {
            raw = String(trimmedFolder)
        }
        return sanitize(raw)
    }

    private static func lastComponent(of folder: String, home: String) -> String? {
        let trimmedFolder = trimTrailingSlashes(folder)
        guard !trimmedFolder.isEmpty else { return nil }
        let trimmedHome = trimTrailingSlashes(home)
        if !trimmedHome.isEmpty, trimmedFolder == trimmedHome { return "~" }
        guard let name = trimmedFolder.split(separator: "/").last else { return nil }
        return sanitize(String(name))
    }

    private static func trimTrailingSlashes(_ path: String) -> Substring {
        var end = path.endIndex
        while end > path.startIndex, path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return path[..<end]
    }

    /// Turns control characters and Unicode line separators into spaces so a single-line row never breaks.
    private static func sanitize(_ text: String) -> String? {
        let scalars = text.unicodeScalars.map { scalar -> UnicodeScalar in
            let v = scalar.value
            if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) || v == 0x2028 || v == 0x2029 {
                return " "
            }
            return scalar
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
        return cleaned.contains(where: { !$0.isWhitespace }) ? cleaned : nil
    }
}
