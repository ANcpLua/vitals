import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class ClaudeMonitor {
    var processes: [ProcessView] = []
    var onChange: (() -> Void)?
    var onAuthentication: ((ClaudeTelemetrySnapshot) -> Void)?

    private let home = ClaudeHome()
    private let client = ClaudeTelemetryClient()
    private let transcriptScanner = SessionTranscriptScanner()
    private var pollTask: Task<Void, Never>?
    private var telemetry: ClaudeTelemetrySnapshot?
    private var alertState = ClaudeAlertState()
    private var refreshInFlight = false
    private var usageSuspended = false

    private var sessions = ClaudeSessionsSnapshot.empty
    private var mailAddresses: [String: String] = [:]
    private var burns: [Int32: SessionBurn] = [:]
    private var caches: [Int32: SessionCache] = [:]
    private var autoFixSessions: [Int32: AutoFixSession] = [:]
    private var scanInFlight = false
    private var sessionsScannedAt = Date.distantPast
    private static let sessionScanInterval: TimeInterval = 30

    private var pullRequests: [String: PullRequestStatus] = [:]
    private var pullRequestsFetchedAt = Date.distantPast
    private var pullRequestFetchInFlight = false

    var hasTelemetry: Bool { telemetry != nil }
    var sessionDirectories: [String] { sessions.sessions.map(\.cwd) }

    func setMailAddresses(_ addresses: [String: String]) {
        let normalized = addresses.reduce(into: [String: String]()) { result, entry in
            if !entry.value.isEmpty { result[entry.key.lowercased()] = entry.value }
        }
        guard normalized != mailAddresses else { return }
        mailAddresses = normalized
        onChange?()
    }

    var refreshHint: String {
        if refreshInFlight { return "Refreshing…" }
        guard let telemetry else { return "Not fetched yet" }
        let age = Format.age(since: telemetry.capturedAt)
        return age == "just now" ? "Updated just now" : "Updated \(age) ago"
    }

    func start() {
        guard pollTask == nil else { return }
        refreshTelemetry()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self else { return }
                self.refreshTelemetry()
            }
        }
    }

    deinit { pollTask?.cancel() }

    func manualRefresh() {
        usageSuspended = false
        refreshTelemetry()
        onChange?()
    }

    private func refreshTelemetry() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        let includeUsage = !usageSuspended
        Task { [weak self, client] in
            let result = await client.fetch(includeUsage: includeUsage)
            guard let self else { return }
            refreshInFlight = false
            if includeUsage {
                if result.usage.isAccessDenied { usageSuspended = true }
                onAuthentication?(result)
            }
            let snapshot = result.keepingUsage(from: telemetry)
            telemetry = snapshot
            let decision = ClaudeAlerts.evaluate(snapshot: snapshot, previous: alertState)
            alertState = decision.state
            for alert in decision.triggered { Notifier.deliver(alert) }
            refreshSessions()
            // Refresh can re-enable usage while a status-only poll is in flight.
            if !includeUsage && !usageSuspended { refreshTelemetry() }
            onChange?()
        }
    }

    func model() -> ClaudeSectionModel? {
        guard let telemetry else { return nil }
        var autoFix = autoFixSessions
        for (pid, fix) in autoFix { autoFix[pid]?.status = pullRequests[fix.pr.reference] }
        var usage: [Int32: ProcessUsage] = [:]
        for process in processes where autoFix[process.pid] != nil {
            usage[process.pid] = ProcessUsage(cpuPercent: process.cpuPercent, footprintBytes: process.footprintBytes)
        }
        return ClaudeSectionModel(telemetry: telemetry, sessions: sessions, now: Date(),
                                  burns: burns, caches: caches, autoFix: autoFix, processes: usage,
                                  mailAddresses: mailAddresses)
    }

    /// The menu reads the registry each visible tick. Transcript reads run
    /// separately so the cached results can be displayed immediately.
    func refreshSessions() {
        let now = Date()
        sessions = ClaudeSessionStore.load(home: home, now: now, keeping: Set(autoFixSessions.keys))
        guard !scanInFlight, now.timeIntervalSince(sessionsScannedAt) >= Self.sessionScanInterval else { return }
        scanInFlight = true
        sessionsScannedAt = now
        let root = home.root
        let candidates = processes.filter { $0.name == "claude" }.map(\.pid)
        let scan = Task.detached(priority: .utility) { [transcriptScanner] in
            Self.scanSessions(candidates: candidates, root: root, now: now, scanner: transcriptScanner)
        }
        Task { [weak self] in
            let result = await scan.value
            guard let self else { return }
            scanInFlight = false
            burns = Dictionary(uniqueKeysWithValues: result.burns.map { ($0.pid, $0) })
            caches = result.caches
            if autoFixSessions.keys != result.autoFix.keys {
                sessions = ClaudeSessionStore.load(home: home, keeping: Set(result.autoFix.keys))
            }
            autoFixSessions = result.autoFix
            refreshPullRequests()
            onChange?()
        }
    }

    /// Also used by `vitals sessions-preview`.
    nonisolated static func scanSessions(
        candidates: [Int32], root: URL, now: Date, scanner: SessionTranscriptScanner = SessionTranscriptScanner()
    ) -> SessionTranscriptSnapshot {
        let home = ClaudeHome(root: root)
        let registry = ClaudeSessionStore.load(home: home, now: now, staleAfter: .infinity).sessions
        var arguments: [Int32: [String]] = [:]
        for pid in Set(candidates + registry.map(\.pid)) {
            arguments[pid] = ProcessArguments.read(pid)
        }
        let autoFix = AutoFixMatch.sessions(records: DesktopSessionStore.load(), registry: registry, arguments: arguments)
        let sessions = ClaudeSessionStore.load(home: home, now: now, keeping: Set(autoFix.keys)).sessions
        return scanner.scan(sessions, autoFix: autoFix, home: home, now: now)
    }

    private func refreshPullRequests() {
        let now = Date()
        guard !pullRequestFetchInFlight,
              now.timeIntervalSince(pullRequestsFetchedAt) >= GitHubPullRequests.refreshInterval
        else { return }
        let due = autoFixSessions.values.map(\.pr).filter { pullRequests[$0.reference]?.isFinal != true }
        guard !due.isEmpty else { return }
        pullRequestFetchInFlight = true
        pullRequestsFetchedAt = now
        let fetch = Task.detached(priority: .utility) {
            var statuses: [String: PullRequestStatus] = [:]
            for pr in due where statuses[pr.reference] == nil {
                statuses[pr.reference] = GitHubPullRequests.fetch(pr, now: now)
            }
            return statuses
        }
        Task { [weak self] in
            let statuses = await fetch.value
            guard let self else { return }
            pullRequestFetchInFlight = false
            pullRequests.merge(statuses) { _, new in new }
            onChange?()
        }
    }
}
