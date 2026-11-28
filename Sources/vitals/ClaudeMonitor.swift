import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class ClaudeMonitor {
    var processes: [ProcessView] = []
    var menuIsOpen = false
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

    private var lastScan: Scan?
    private var peers: [AgentMailPeer] = []
    private var pendingQuestions: Set<String> = []
    private let observer = SessionRegistryObserver()
    private var registryDirty = true
    private var registryEvent: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var scanInFlight = false
    private var pullRequests: [String: PullRequestStatus] = [:]
    private var pullRequestsFetchedAt = Date.distantPast
    private var pullRequestFetchInFlight = false

    var hasTelemetry: Bool { telemetry != nil }
    var sessionDirectories: [String] { lastScan?.sessions.sessions.map(\.cwd) ?? [] }

    func setRoster(_ peers: [AgentMailPeer]) {
        guard self.peers != peers else { return }
        self.peers = peers
        onChange?()
    }

    /// Replace the complete set on each question scanner update, including clears.
    func setPendingQuestions(_ names: Set<String>) {
        guard pendingQuestions != names else { return }
        pendingQuestions = names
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
        refreshSessions()
        sessionTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                // Liveness, rolling burn, desktop PR state and instruction edits also
                // change without a registry event. Reuse the cached registry here.
                guard let self else { return }
                if menuIsOpen || Date().timeIntervalSince(lastScan?.scannedAt ?? .distantPast) >= 60 {
                    scan()
                }
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self else { return }
                self.refreshTelemetry()
            }
        }
    }

    deinit {
        pollTask?.cancel()
        sessionTask?.cancel()
        registryEvent?.cancel()
    }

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
            // Refresh can re-enable usage while a status-only poll is in flight.
            if !includeUsage && !usageSuspended { refreshTelemetry() }
            onChange?()
        }
    }

    var statusByPeerName: [String: AgentRowStatus] { model().statusByPeerName }

    func model() -> ClaudeSectionModel {
        let telemetry = telemetry ?? ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .unavailable, label: "PENDING", detail: ""),
            usage: .unavailable("Fetching usage…"), capturedAt: .distantPast)
        var autoFix = lastScan?.transcripts.autoFix ?? [:]
        for (pid, fix) in autoFix { autoFix[pid]?.status = pullRequests[fix.pr.reference] }
        var usage: [Int32: ProcessUsage] = [:]
        for process in processes where autoFix[process.pid] != nil {
            usage[process.pid] = ProcessUsage(cpuPercent: process.cpuPercent, footprintBytes: process.footprintBytes)
        }
        return ClaudeSectionModel(telemetry: telemetry, sessions: lastScan?.sessions ?? .empty, now: Date(),
                                  burns: lastScan?.burns ?? [:], caches: lastScan?.transcripts.caches ?? [:],
                                  autoFix: autoFix, processes: usage,
                                  peers: peers, pendingQuestions: pendingQuestions, hiddenSessions: lastScan?.hidden ?? [])
    }

    /// Also reconcile when opening the menu after sleep or a missing directory.
    func refreshSessions() {
        registryDirty = true
        scan()
    }

    private func registryChanged() {
        registryDirty = true
        guard registryEvent == nil else { return }
        registryEvent = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.registryEvent = nil
            self?.scan()
        }
    }

    private func scan() {
        guard !scanInFlight else { return }
        scanInFlight = true
        let reload = registryDirty
        let prior = lastScan
        registryDirty = false
        let candidates = processes.filter { $0.name == "claude" }.map(\.pid)
        let scan = Task.detached(priority: .utility) { [home, transcriptScanner] in
            Self.scanSessions(candidates: candidates, root: home.root, now: Date(),
                              scanner: transcriptScanner, prior: prior, reloadRegistry: reload)
        }
        Task { [weak self] in
            let result = await scan.value
            guard let self else { return }
            scanInFlight = false
            lastScan = result
            observer.observe(directory: home.sessionsDirectory, pids: result.registry.map(\.pid)) { [weak self] in
                self?.registryChanged()
            }
            refreshPullRequests()
            onChange?()
            if registryDirty, registryEvent == nil { self.scan() }
        }
    }

    struct Scan: Sendable {
        let registry: [ClaudeSession]
        let sessions: ClaudeSessionsSnapshot
        let hidden: Set<String>
        let transcripts: SessionTranscriptSnapshot
        let scannedAt: Date
        let burns: [Int32: SessionBurn]
    }

    nonisolated static func scanSessions(
        candidates: [Int32], root: URL, now: Date, scanner: SessionTranscriptScanner = SessionTranscriptScanner(),
        prior: Scan? = nil, reloadRegistry: Bool = true
    ) -> Scan {
        let home = ClaudeHome(root: root)
        let cached = reloadRegistry ? nil : prior?.registry
        let registry = cached?.filter { ClaudeSessionStore.processIsAlive($0.pid) }
            ?? ClaudeSessionStore.load(home: home, now: now, staleAfter: .infinity).sessions
        // A registry status write can change row order and turn state without
        // invalidating transcript facts. Keep bursty writes off the desktop
        // record enumerator and the per-session transcript scanner.
        if let prior, now.timeIntervalSince(prior.scannedAt) < 30, registry.count == prior.registry.count {
            let previous = Dictionary(grouping: prior.registry, by: \.pid)
            let sameProcesses = registry.allSatisfy { current in
                guard let old = previous[current.pid]?.first else { return false }
                return current.sessionId == old.sessionId && current.startedAt == old.startedAt
                    && current.hostSessionId == old.hostSessionId && current.cwd == old.cwd
            }
            if sameProcesses {
                let sessions = visible(registry, now: now, hidden: prior.hidden, fixes: prior.transcripts.autoFix)
                return Scan(registry: registry, sessions: sessions, hidden: prior.hidden, transcripts: prior.transcripts,
                            scannedAt: prior.scannedAt, burns: prior.burns)
            }
        }
        var arguments: [Int32: [String]] = [:]
        for pid in Set(candidates + registry.map(\.pid)) {
            arguments[pid] = ProcessArguments.read(pid)
        }
        let fixes = AutoFixMatch.sessions(records: DesktopSessionStore.load(), registry: registry, arguments: arguments)
        let mailDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/agent-mail")
        let hidden = Set(registry.filter {
            $0.isMailWorker(arguments: arguments[$0.pid], directory: mailDirectory)
        }.map { $0.sessionId.lowercased() })
        let sessions = visible(registry, now: now, hidden: hidden, fixes: fixes)
        let transcripts = scanner.scan(sessions.sessions, autoFix: fixes, home: home, now: now)
        let burns = transcripts.burns.reduce(into: [Int32: SessionBurn]()) { $0[$1.pid] = $1 }
        return Scan(registry: registry, sessions: sessions, hidden: hidden, transcripts: transcripts, scannedAt: now, burns: burns)
    }

    private nonisolated static func visible(_ registry: [ClaudeSession], now: Date, hidden: Set<String>,
                                            fixes: [Int32: AutoFixSession]) -> ClaudeSessionsSnapshot {
        let keeping = Set(fixes.keys)
        let sessions = registry.filter {
            !hidden.contains($0.sessionId.lowercased()) && ClaudeSessionStore.isCurrent($0, now: now, keeping: keeping)
        }
        return ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now)
    }

    private func refreshPullRequests() {
        let now = Date()
        guard !pullRequestFetchInFlight,
              now.timeIntervalSince(pullRequestsFetchedAt) >= GitHubPullRequests.refreshInterval
        else { return }
        guard let lastScan else { return }
        let due = lastScan.transcripts.autoFix.values.map(\.pr).filter { pullRequests[$0.reference]?.isFinal != true }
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
