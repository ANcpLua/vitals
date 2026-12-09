import AppKit
import VitalsClaude
import VitalsCore

@MainActor
enum PreviewCommands {
    static func sessions(_ arguments: [String]) throws {
        let directory = try directory(for: "sessions-preview", arguments: arguments)
        let now = Date()
        let telemetry = ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .unavailable, label: "PREVIEW", detail: ""),
            usage: .unavailable("usage not read in preview"),
            capturedAt: now
        )
        let sample = try? SystemCommands.sample()
        let candidates = (sample?.processes ?? []).filter { $0.name == "claude" }.map(\.pid)
        let agyPIDs = (sample?.processes ?? []).filter { $0.name == "agy" }.map(\.pid)
        let browsers = Set((sample?.processes ?? []).map(\.name))
        let scan = ClaudeMonitor.scanSessions(
            candidates: candidates,
            agyPIDs: sample == nil ? nil : agyPIDs,
            runningBrowsers: sample == nil ? nil : browsers,
            root: ClaudeHome().root,
            now: now
        )
        var autoFix = scan.transcripts.autoFix
        for (pid, fix) in autoFix { autoFix[pid]?.status = GitHubPullRequests.fetch(fix.pr, now: now) }
        var processes: [Int32: ProcessUsage] = [:]
        for process in sample?.processes ?? [] where autoFix[process.pid] != nil {
            processes[process.pid] = ProcessUsage(cpuPercent: process.cpuPercent, footprintBytes: process.footprintBytes)
        }
        let live = ClaudeSectionModel(
            telemetry: telemetry,
            sessions: scan.discovery.sessions,
            now: now,
            burns: scan.transcripts.burns(at: now),
            caches: scan.transcripts.caches,
            autoFix: autoFix,
            processes: processes,
            gemini: scan.gemini.sessions,
            peers: RegisteredRoster.snapshot(),
            hiddenSessions: scan.discovery.hidden,
            transcripts: scan.transcriptGroups
        )
        let liveURL = directory.appendingPathComponent("live.png")
        let samplesURL = directory.appendingPathComponent("samples.png")
        try SessionsPreview.write(live, to: liveURL)
        try SessionsPreview.write(SessionsPreview.samples(now: now, telemetry: telemetry), to: samplesURL)
        Printer.out("wrote \(liveURL.path)")
        Printer.out("wrote \(samplesURL.path)")
    }

    static func placement(_ arguments: [String]) throws {
        let directory = try directory(for: "placement-preview", arguments: arguments)
        let panel = PlacementPanel()
        let wave: [Double?] = (0..<120).map { 7 + 3 * sin(Double($0) / 9) }
        try panel.writePreview(nil, mbit: 0, best: 0, values: [], to: directory.appendingPathComponent("off.png"))
        for (name, mbit) in [("good", 9.6), ("fair", 7.0), ("poor", 3.1)] {
            let verdict = Placement.decide(uploadMbit: mbit, lostPing: false, reference: 10)
            try panel.writePreview(verdict, mbit: mbit, best: 10, values: wave, to: directory.appendingPathComponent("\(name).png"))
        }
        Printer.out("wrote off, good, fair and poor to \(directory.path)")
    }

    /// The clipboard panel in its states, drawn with a synthetic history in a temporary store.
    static func clipboard(_ arguments: [String]) throws {
        let directory = try directory(for: "clipboard-preview", arguments: arguments)
        let names = try MainActor.assumeIsolated { try ClipboardPanelChecks.writePreviews(to: directory) }
        Printer.out("wrote \(names.joined(separator: ", ")) to \(directory.path)")
    }

    private static func directory(for command: String, arguments: [String]) throws -> URL {
        guard let path = arguments.first else { throw CommandError.usage("\(command) <directory>") }
        AccessoryApplication.shared()
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
