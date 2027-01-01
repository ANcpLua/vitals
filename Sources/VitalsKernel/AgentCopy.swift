import Foundation
import VitalsCore

/// What **Copy** and **Copy full** put on the clipboard for one agent, for another agent to go on from. Both name files and
/// hold nothing out of them: the text stays small however long the chat is, and what stands in a log, a key included, gets
/// neither into the clipboard's history nor into the chat it is pasted in.
public struct AgentCopy: Sendable {
    private let summary: AgentSessionCopy
    private let logs: AgentTranscriptGroup?

    public init(summary: AgentSessionCopy, logs: AgentTranscriptGroup?) {
        self.summary = summary
        self.logs = logs
    }

    /// Reads the log through for its compactions, so a click takes it away from the main thread (`Clipboard.read`).
    public func text(full: Bool, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        guard let logs, let current = logs.current else { return summary.text }
        let compaction = LogCompaction.find(in: current.path)
        var summary = summary
        if full {
            summary.transcriptPaths = logs.detailPathLines(homeDirectory: home.path, compaction: compaction)
            summary.notes = kept(logs.files, home: home)
        } else {
            summary.transcriptPaths = logs.currentLogLines(homeDirectory: home.path, compaction: compaction)
            let name = summary.isAddress ? summary.primary : current.sessionId
            summary.notes = ["Earlier logs, subagents, notes and the rest: vitals copy \(name) --full"]
        }
        return summary.text
    }

    /// What Claude Code, agy and the mods keep of the agent outside its logs, as far as it is there now.
    private func kept(_ files: [TranscriptLink], home: URL) -> [String] {
        let mods = home.appendingPathComponent(".local/state")
        let ids = files.map { $0.sessionId.lowercased() }
        var lines: [String] = []
        func add(_ label: String, _ url: URL, _ count: String = "") {
            lines.append("  \(label): \(AgentTranscriptFormat.abbreviate(url.path, homeDirectory: home.path))\(count)")
        }

        // The mod `note` calls the file by the agent's number, by its name or by its session.
        let names = summary.isAddress ? [summary.primary, summary.originalAddress].compactMap(\.self) + summary.earlierNames : []
        let known = Set((ids + names).map(Self.lasting))
        for note in Self.contents(mods.appendingPathComponent("interoception/notes"))
        where note.pathExtension == "md" && known.contains(Self.lasting(note.deletingPathExtension().lastPathComponent)) {
            add("their note to themselves, no orders for you", note, " (\(Self.written(note)))")
        }
        for paste in Self.contents(mods.appendingPathComponent("rucksack/bricks"))
        where ids.contains(where: { paste.lastPathComponent.hasPrefix($0.prefix(8) + "-") }) {
            add("rucksack, a long paste", paste, " (\(Self.written(paste)))")
        }
        for folder in ["trails", "agy-trails"] {
            for trail in Self.contents(mods.appendingPathComponent("interoception/\(folder)"))
            where ids.contains(trail.deletingPathExtension().lastPathComponent.lowercased()) {
                add("trail, with the files they wrote and their repositories", trail)
            }
        }
        for file in files {
            let log = URL(fileURLWithPath: file.path)
            let agyLogs = "/.system_generated/logs"
            if log.deletingLastPathComponent().path.hasSuffix(agyLogs) {
                let brain = URL(fileURLWithPath: String(log.deletingLastPathComponent().path.dropLast(agyLogs.count)))
                let tasks = brain.appendingPathComponent(".system_generated/tasks")
                let count = Self.contents(tasks).filter { $0.pathExtension == "log" }.count
                if count > 0 { add("output of their commands", tasks, " (\(count) .log)") }
                add("brain", brain)
            } else {
                let session = log.deletingPathExtension()
                for (label, folder) in [
                    ("long results of their tools", session.appendingPathComponent("tool-results")),
                    ("their workflows, with scripts and results", session.appendingPathComponent("workflows")),
                    ("files they were sent", home.appendingPathComponent(".claude/uploads/\(session.lastPathComponent)"))
                ] {
                    let count = Self.contents(folder).count
                    if count > 0 { add(label, folder, " (\(count) entries)") }
                }
            }
        }
        return lines.isEmpty ? [] : ["Beside the logs:"] + lines
    }

    /// What stays of a name when the agent changes its role or its model: `local-7` of `localWorker-7`, and the end of
    /// `neon-vitals-0123456789`, which is `helium-vitals-0123456789` later.
    private static func lasting(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "^@", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^local(orchestrator|worker)-", with: "local-", options: .regularExpression)
            .replacingOccurrences(of: "^.*-(?=[0-9a-f]{10}$)", with: "", options: .regularExpression)
    }

    /// The newest first. Empty where there is no such folder. By name, because the list of URLs has `/private/var` for `/var`,
    /// and then nothing would be shortened to `~`.
    private static func contents(_ folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.map { folder.appendingPathComponent($0) }
            .map { ($0, changed($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func changed(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private static func written(_ file: URL) -> String {
        changed(file).formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space)
            .time(includingFractionalSeconds: false))
    }
}
