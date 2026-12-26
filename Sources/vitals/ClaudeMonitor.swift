import CoreServices
import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
final class ClaudeMonitor {
    var processes: [ProcessView] = [] {
        didSet {
            // The existing CPU sample already observes process arrival and exit.
            let tracked = lastScan.map { Set($0.discovery.sessions.sessions.map(\.pid)) } ?? []
            var pids: Set<Int32> = []
            var agy: Set<Int32> = []
            var present: Set<Int32> = []
            for process in processes {
                let name = process.name
                if name == "claude" {
                    pids.insert(process.pid)
                } else if name == "agy" {
                    agy.insert(process.pid)
                }
                if !tracked.isEmpty, tracked.contains(process.pid) {
                    present.insert(process.pid)
                }
            }
            if pids != claudePIDs || agy != agyPIDs || present != presentSessions {
                claudePIDs = pids
                agyPIDs = agy
                presentSessions = present
                invalidate(discovery: true)
            }
        }
    }
    private var claudePIDs: Set<Int32> = []
    private var agyPIDs: Set<Int32> = []
    private var presentSessions: Set<Int32> = []
    var isVisible: () -> Bool = { false }
    /// How far apart the readings are, by what is open.
    var readingPause: () -> Duration = { ScanPace.window }
    var onChange: (() -> Void)?
    var onAuthentication: ((ClaudeTelemetrySnapshot) -> Void)?

    private let home = ClaudeHome()
    private let geminiHome = GeminiHome()
    private let client = ClaudeTelemetryClient()
    private let geminiUsageClient = GeminiUsageClient()
    private let transcriptScanner = SessionTranscriptScanner()
    private let transcriptLedger = TranscriptLedgerStore()
    private var pollTask: Task<Void, Never>?
    private var telemetry: ClaudeTelemetrySnapshot?
    private var geminiUsage: GeminiUsageSnapshot?
    private var geminiUsageFetchedAt = Date.distantPast
    private var geminiUsageInFlight = false
    private var alertState = ClaudeAlertState()
    private var geminiAlertState = GeminiUsageAlertState()
    private var refreshInFlight = false
    private var usageSuspended = false

    private var lastScan: Scan?
    private var recent: (until: ContinuousClock.Instant, model: ClaudeSectionModel)?
    private var peers: [AgentMailPeer] = []
    /// The mail roster, nil until agent-mail has answered once.
    private(set) var roster: [AgentMailPeer]? { didSet { recent = nil } }
    /// Signed in, but in no reading yet.
    private var awaited: Set<String> = [] { didSet { recent = nil } }
    private var pendingQuestions: Set<String> = []
    private let observer = SessionRegistryObserver()
    private var registryDirty = true
    private var registryEvent: Task<Void, Never>?
    private var lastScanStarted: ContinuousClock.Instant?
    /// The guard outside of the app asks Vitals to use less, so what can wait does.
    var isSlowed = false
    private var soughtInVain: Set<String> = []
    private var cacheReleaseTask: Task<Void, Never>?
    private var detailsDirty = true
    private var scanInFlight = false
    private var pullRequests: [String: PullRequestStatus] = [:]
    private var pullRequestsFetchedAt = Date.distantPast
    private var pullRequestFetchInFlight = false

    var hasTelemetry: Bool { telemetry != nil }
    var sessionDirectories: [String] { Set(lastScan?.discovery.sessions.sessions.map(\.cwd) ?? []).sorted() }

    func setRoster(_ peers: [AgentMailPeer]) {
        let first = roster == nil
        roster = peers
        guard first || self.peers != peers else { return }
        let oldAgyIDs = AgentSessionRow.liveAgySessionIDs(from: self.peers)
        self.peers = peers
        if AgentSessionRow.liveAgySessionIDs(from: peers) != oldAgyIDs {
            invalidate(discovery: true)
        }
        // An agent that signed in and is not on the board yet does not wait for the window's pace. One that no
        // reading finds, such as a chat whose process is gone, is looked for once.
        let missing = missing()
        soughtInVain.formIntersection(missing)
        if isVisible() {
            awaited = missing.subtracting(soughtInVain)
            if !awaited.isEmpty { hurry() }
        }
        changed()
    }

    /// Who signed in, by session, and is in no reading.
    private func missing() -> Set<String> {
        let shown = (lastScan?.discovery.sessions.sessions.map(\.sessionId) ?? []) + (lastScan?.gemini.sessions.map(\.sessionId) ?? [])
        return Set(peers.filter { $0.live && $0.harnessKind == .claude }.map { $0.session.lowercased() })
            .union(AgentSessionRow.liveAgySessionIDs(from: peers))
            .subtracting(shown.map { $0.lowercased() })
    }

    /// agent-mail is about to be asked again after a while without watching: until it answers, nobody is
    /// known not to have signed in meanwhile.
    func rosterIsStale() { roster = nil }

    /// Replace the complete set on each question scanner update, including clears.
    func setPendingQuestions(_ names: Set<String>) {
        guard pendingQuestions != names else { return }
        pendingQuestions = names
        changed()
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
        refreshGeminiUsage(force: true)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60), tolerance: .seconds(5)) } catch { return }
                guard let self else { return }
                self.refreshTelemetry()
                self.refreshGeminiUsage(force: false)
                if self.isVisible() { self.refreshPullRequests() }
            }
        }
    }

    deinit {
        pollTask?.cancel()
        registryEvent?.cancel()
        cacheReleaseTask?.cancel()
    }

    /// What **+** or **×** changed in Active Sessions: draws the block again from local data, without
    /// asking the usage endpoint.
    func shadowChanged() {
        changed()
    }

    func manualRefresh() {
        usageSuspended = false
        refreshTelemetry(forceCredentialReload: true)
        refreshGeminiUsage(force: true)
        changed()
    }

    private func refreshGeminiUsage(force: Bool) {
        let now = Date()
        guard !geminiUsageInFlight,
              force || now.timeIntervalSince(geminiUsageFetchedAt) >= GeminiUsageClient.pollInterval else { return }
        geminiUsageInFlight = true
        geminiUsageFetchedAt = now
        Task { [weak self, geminiUsageClient] in
            let result = await geminiUsageClient.fetch()
            guard let self else { return }
            geminiUsageInFlight = false
            let snapshot = result.keepingUsage(from: geminiUsage)
            geminiUsage = snapshot
            let decision = GeminiUsageAlerts.evaluate(snapshot: snapshot, previous: geminiAlertState)
            geminiAlertState = decision.state
            for alert in decision.triggered { Notifier.deliver(alert) }
            changed()
        }
    }

    private func refreshTelemetry(forceCredentialReload: Bool = false) {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        let includeUsage = !usageSuspended
        Task { [weak self, client] in
            let result = await client.fetch(includeUsage: includeUsage, forceCredentialReload: forceCredentialReload)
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
            changed()
        }
    }

    var statusByPeerName: [String: AgentRowStatus] { model().statusByPeerName }
    var mailActivity: AgentMailActivity { model().mailActivity }

    private func changed() {
        recent = nil
        onChange?()
    }

    /// One change asks for the model up to six times, for agent-mail, the windows and the menu. They
    /// get the same one; the ages in it are at most a tenth of a second old.
    func model() -> ClaudeSectionModel {
        if let recent, ContinuousClock.now < recent.until { return recent.model }
        let model = buildModel()
        recent = (ContinuousClock.now + .milliseconds(100), model)
        return model
    }

    private func buildModel() -> ClaudeSectionModel {
        let telemetry = telemetry ?? ClaudeTelemetrySnapshot(
            health: ClaudeHealth(level: .unavailable, label: "PENDING", detail: ""),
            usage: .unavailable("Fetching usage…"), capturedAt: .distantPast)
        var autoFix = lastScan?.transcripts.autoFix ?? [:]
        for (pid, fix) in autoFix { autoFix[pid]?.status = pullRequests[fix.pr.reference] }
        var usage: [Int32: ProcessUsage] = [:]
        for process in processes where autoFix[process.pid] != nil {
            usage[process.pid] = ProcessUsage(cpuPercent: process.cpuPercent, footprintBytes: process.footprintBytes)
        }
        let groups = lastScan?.transcriptGroups ?? [:]
        var stickyTitles: [Int32: String] = [:]
        for session in lastScan?.discovery.sessions.sessions ?? [] {
            if let title = groups["claude:\(session.pid)"]?.stickyCustomTitle {
                stickyTitles[session.pid] = title
            }
        }
        var model = ClaudeSectionModel(telemetry: telemetry, geminiUsage: geminiUsage ?? .empty,
                                  sessions: lastScan?.discovery.sessions ?? .empty, now: Date(),
                                  burns: lastScan?.transcripts.burns(at: Date(), stickyCustomTitles: stickyTitles) ?? [:],
                                  caches: lastScan?.transcripts.caches ?? [:],
                                  autoFix: autoFix, processes: usage,
                                  gemini: lastScan?.gemini.sessions ?? [],
                                  peers: peers, pendingQuestions: pendingQuestions,
                                  hiddenSessions: lastScan?.discovery.hidden ?? [],
                                  shadow: WebChatShadowStore().load(), transcripts: groups,
                                  starters: lastScan?.starters ?? [:], awaited: awaited)
        model.rosterRead = roster != nil
        return model
    }

    /// Opening a consumer consumes accumulated events. Quiet reopenings reuse the snapshot.
    func refreshSessions() {
        cacheReleaseTask?.cancel()
        cacheReleaseTask = nil
        // What waited for the window's pace is read now.
        registryEvent?.cancel()
        registryEvent = nil
        if !observer.isObserving {
            registryDirty = true
            detailsDirty = true
        }
        // Nobody who signed in unseen is drawn before the reading that tells who started them.
        awaited = missing().subtracting(soughtInVain)
        scanIfNeeded()
        refreshPullRequests()
    }

    /// A window that shows agents was covered or came back into view.
    func visibilityChanged() {
        if isVisible() { refreshSessions() } else { scheduleCacheRelease() }
    }

    /// Stops filesystem observation immediately while all UI surfaces are closed or covered, then
    /// drops transcript and browser-session caches after a minute. Keeps `lastScan`'s
    /// small rendered summary so reopening shows rows without a blank flash.
    func scheduleCacheRelease() {
        cacheReleaseTask?.cancel()
        guard !isVisible() else {
            cacheReleaseTask = nil
            return
        }
        registryEvent?.cancel()
        registryEvent = nil
        observer.stop()
        registryDirty = true
        detailsDirty = true
        cacheReleaseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60), tolerance: .seconds(10)) } catch { return }
            guard let self, !self.isVisible() else { return }
            self.transcriptScanner.clearCache()
            Task.detached(priority: .utility) { [transcriptLedger = self.transcriptLedger] in transcriptLedger.release() }
            GeminiSessionStore.clearCaches()
            self.detailsDirty = true
            self.cacheReleaseTask = nil
        }
    }

    private func invalidate(discovery: Bool) {
        registryDirty = registryDirty || discovery
        detailsDirty = true
        guard isVisible(), registryEvent == nil else { return }
        let delay = ScanPace.delay(pause: readingPause(),
                                   sinceLast: lastScanStarted.map { $0.duration(to: .now) }, slowed: isSlowed)
        registryEvent = Task { [weak self] in
            do { try await Task.sleep(for: delay, tolerance: delay / 10) } catch { return }
            self?.registryEvent = nil
            self?.scanIfNeeded()
        }
    }

    private func hurry() {
        registryDirty = true
        detailsDirty = true
        guard isVisible() else { return }
        registryEvent?.cancel()
        let delay = ScanPace.hurried(sinceLast: lastScanStarted.map { $0.duration(to: .now) })
        registryEvent = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.registryEvent = nil
            self?.scanIfNeeded()
        }
    }

    private func scanIfNeeded() {
        guard isVisible(), detailsDirty, !scanInFlight else { return }
        scanInFlight = true
        lastScanStarted = .now
        let prior = registryDirty ? nil : lastScan?.discovery
        registryDirty = false
        detailsDirty = false
        awaited = missing().subtracting(soughtInVain)
        let sought = awaited
        let candidates = Array(claudePIDs)
        let agyCandidates = Array(agyPIDs)
        let detachedSharedIDs = AgentSessionRow.liveAgySessionIDs(from: peers)
        // Replay events from before the read when new roots are installed.
        let since = FSEventsGetCurrentEventId()
        let task = Task.detached(priority: .utility) { [home, geminiHome, transcriptScanner, transcriptLedger] in
            Self.scanSessions(candidates: candidates, agyPIDs: agyCandidates, runningBrowsers: [],
                              detachedSharedIDs: detachedSharedIDs,
                              root: home.root, geminiRoot: geminiHome.root, now: Date(),
                              scanner: transcriptScanner, ledgerStore: transcriptLedger, discovery: prior)
        }
        Task { [weak self] in
            let result = await task.value
            guard let self else { return }
            scanInFlight = false
            lastScan = result
            // Who was awaited when this reading began has been looked for.
            soughtInVain.formUnion(sought)
            awaited.subtract(sought)
            presentSessions = Set(processes.map(\.pid)).intersection(result.discovery.sessions.sessions.map(\.pid))
            if isVisible() {
                observer.observe(result.paths, since: since) { [weak self] discovery in
                    self?.invalidate(discovery: discovery)
                }
                refreshPullRequests()
            } else {
                observer.stop()
                registryDirty = true
                detailsDirty = true
            }
            changed()
            if !awaited.isEmpty { hurry() } else if detailsDirty && isVisible() { invalidate(discovery: registryDirty) }
        }
    }

    struct Discovery: Sendable {
        let sessions: ClaudeSessionsSnapshot
        let hidden: Set<String>
        let fixes: [Int32: AutoFixSession]
    }

    struct Scan: Sendable {
        let discovery: Discovery
        let gemini: GeminiSessionsSnapshot
        let paths: SessionEventPaths
        let transcripts: SessionTranscriptSnapshot
        let transcriptGroups: [String: AgentTranscriptGroup]
        /// By pid; who started an agent, for those another agent did.
        let starters: [Int32: AgentStarter]
    }

    nonisolated static func scanSessions(
        candidates: [Int32],
        agyPIDs: [Int32]? = nil,
        runningBrowsers: Set<String>? = nil,
        detachedSharedIDs: Set<String> = [],
        root: URL,
        geminiRoot: URL = GeminiHome().root,
        now: Date,
        scanner: SessionTranscriptScanner = SessionTranscriptScanner(),
        ledgerStore: TranscriptLedgerStore? = nil,
        discovery: Discovery? = nil
    ) -> Scan {
        let home = ClaudeHome(root: root)
        let gHome = GeminiHome(root: geminiRoot)
        let agents = discovery ?? discover(home: home, candidates: candidates, now: now)
        let sessions = agents.sessions.sessions
        let gemini = GeminiSessionStore.load(
            home: gHome,
            agyPIDs: agyPIDs,
            runningProcessNames: runningBrowsers,
            detachedSharedIDs: detachedSharedIDs,
            now: now
        )
        let browserDirs = GeminiSessionStore.activeBrowserSessionDirectories(
            runningProcessNames: runningBrowsers ?? GeminiSessionStore.watchedBrowserProcessNames
        )
        let existingLedger = ledgerStore?.load() ?? TranscriptEntityLedger()
        var earlierByPID: [Int32: [String]] = [:]
        for session in sessions {
            let procStart = session.processStartedAt ?? ClaudeSessionStore.processStartedAt(session.pid)
            let known = existingLedger.knownSessionIds(
                harness: "claude",
                pid: session.pid,
                processStartedAt: procStart,
                hostSessionId: session.hostSessionId,
                sessionId: session.sessionId
            )
            if known.count > 1 { earlierByPID[session.pid] = known }
        }
        let scanned = scanner.scan(
            sessions, autoFix: agents.fixes, home: home, now: now, earlierSessionIds: earlierByPID
        )
        let groups: [String: AgentTranscriptGroup]
        if let ledgerStore {
            groups = ledgerStore.update { ledger in
                recordAll(scanned: scanned, gemini: gemini.sessions, now: now, into: &ledger)
            }
        } else {
            var transient = TranscriptEntityLedger()
            groups = recordAll(scanned: scanned, gemini: gemini.sessions, now: now, into: &transient)
        }
        let paths = SessionEventPaths(home: home, desktop: DesktopSessionStore.directory(),
                                      sessions: sessions, fixes: agents.fixes,
                                      geminiHome: gHome, geminiSessions: gemini.sessions,
                                      browserSessionDirectories: browserDirs)
        // Asked of each agent now: the process sample is up to 5 s old, and a new helper must not look like a main
        // agent until the next one.
        let pids = Set(sessions.map(\.pid) + gemini.sessions.filter { !$0.isSharedServer }.compactMap(\.pid))
        let agentPIDs = Set(sessions.map(\.pid) + gemini.sessions.compactMap(\.pid))
        let starters = pids.reduce(into: [Int32: AgentStarter]()) { $0[$1] = AgentStarter.of($1, process: Sampler.process, isAgent: agentPIDs.contains) }
        return Scan(discovery: agents, gemini: gemini, paths: paths,
                    transcripts: scanned, transcriptGroups: groups, starters: starters)
    }

    private nonisolated static func recordAll(
        scanned: SessionTranscriptSnapshot,
        gemini: [GeminiSession],
        now: Date,
        into ledger: inout TranscriptEntityLedger
    ) -> [String: AgentTranscriptGroup] {
        var groups: [String: AgentTranscriptGroup] = [:]
        for (pid, observation) in scanned.observations {
            let group = ledger.record(observation)
            if !group.isEmpty {
                groups["claude:\(pid)"] = group
            }
        }
        for entry in gemini where entry.environment == .antigravity {
            let currentFile: TranscriptLink? = entry.transcriptPath.map { path in
                let exists = FileManager.default.fileExists(atPath: path)
                let modified = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    ?? entry.lastActiveAt
                return TranscriptLink(
                    sessionId: entry.sessionId,
                    path: path,
                    fullPath: entry.fullTranscriptPath,
                    firstSeenAt: modified ?? now,
                    modifiedAt: modified,
                    exists: exists,
                    knownTitle: entry.title,
                    isCurrent: true
                )
            }
            let observation = AgentTranscriptObservation(
                harness: "agy",
                pid: entry.pid,
                processStartedAt: entry.processStartedAt,
                sessionId: entry.sessionId,
                currentFile: currentFile,
                subagents: entry.subagents,
                customTitle: entry.title,
                observedAt: now
            )
            let group = ledger.record(observation)
            if !group.isEmpty {
                groups["agy:\(entry.sessionId.lowercased())"] = group
            }
        }
        ledger.prune(now: now)
        return groups
    }

    private nonisolated static func discover(home: ClaudeHome, candidates: [Int32], now: Date) -> Discovery {
        let registry = ClaudeSessionStore.load(home: home, now: now, staleAfter: .infinity).sessions
        var arguments: [Int32: [String]] = [:]
        for pid in Set(candidates + registry.map(\.pid)) {
            arguments[pid] = ProcessArguments.read(pid)
        }
        let fixes = AutoFixMatch.sessions(records: DesktopSessionStore.load(), registry: registry, arguments: arguments)
        let hidden = AgentSessionRow.relayIDs(registry, arguments: arguments)
        let keeping = Set(fixes.keys)
        let sessions = registry.filter {
            !hidden.contains($0.sessionId.lowercased()) && ClaudeSessionStore.isCurrent($0, now: now, keeping: keeping)
        }
        return Discovery(sessions: ClaudeSessionsSnapshot(sessions: sessions, capturedAt: now), hidden: hidden, fixes: fixes)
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
            changed()
        }
    }
}
