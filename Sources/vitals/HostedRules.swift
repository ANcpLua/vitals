import Darwin
import Foundation

/// The two instruction files that the relay serves to hosted chats through its tool `mac_rules`:
/// a Claude chat gets `~/.claude/CLAUDE.md`, a Gemini Web chat `~/.config/hosted-rules/gemini-web.md`.
/// The latter is the "gemini-web" rendering of the dotfiles' `mac.md`, written for a browser chat
/// without a shell (dotfiles 3a33b7e, 2026-12-16); until then Gemini Web got agy's `~/.gemini/GEMINI.md`.
/// Vitals reads exactly these two installed files, as they are, and nothing else from the Mac.
struct HostedRules: Equatable {
    /// `MAX_TEXT` in the relay's `src/protocol.rs` (read 2026-12-08): it keeps no longer file.
    static let limit = 16_000

    static let sources: [(platform: String, path: String)] = [
        ("claude.ai", ".claude/CLAUDE.md"),
        ("gemini-web", ".config/hosted-rules/gemini-web.md"),
    ]

    struct File: Equatable {
        let platform: String
        /// The path below the home folder, for the log and the menu.
        let path: String
        /// The file's text, or nil when it is not pushed.
        let text: String?
        /// Why the file is not pushed.
        let problem: String?
    }

    let files: [File]

    /// What the relay gets: only the files that can be pushed.
    var frame: [[String: String]] {
        files.compactMap { file in file.text.map { ["platform": file.platform, "text": $0] } }
    }

    /// One line per file that is not pushed, for the menu and the log.
    var problems: [String] {
        files.compactMap { file in file.problem.map { "~/\(file.path) \($0)" } }
    }

    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        Self(files: sources.map { source in
            let outcome = load(home.appendingPathComponent(source.path).path)
            return File(platform: source.platform, path: source.path, text: outcome.text, problem: outcome.problem)
        })
    }

    /// Size, modification time and inode of both files: two `stat` calls that say whether a
    /// file changed, also when chezmoi replaced it by a rename.
    static func signature(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        sources.map { source in
            var info = stat()
            guard stat(home.appendingPathComponent(source.path).path, &info) == 0 else { return "missing" }
            return "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        }
    }

    private static func load(_ path: String) -> (text: String?, problem: String?) {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return (nil, "is missing or unreadable") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return (nil, "is not a regular file") }
        guard info.st_size <= off_t(limit) else { return (nil, tooLarge(Int(info.st_size))) }
        guard let data = try? file.read(upToCount: limit + 1) else { return (nil, "is missing or unreadable") }
        guard data.count <= limit else { return (nil, tooLarge(data.count)) }
        guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else {
            return (nil, "is not UTF-8 text")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (nil, "is empty") }
        return (text, nil)
    }

    private static func tooLarge(_ bytes: Int) -> String {
        "has \(bytes) bytes, over the relay's \(limit)"
    }
}
