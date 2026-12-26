import AppKit
import VitalsClaude
import VitalsCore

/// PNG of the section + stacked agent cards on the menu's dark material, for `vitals sessions-preview`.
@MainActor
enum SessionsPreview {
    static func write(_ model: ClaudeSectionModel, options: AgentViewOptions = AgentViewOptions(), to url: URL) throws {
        let wide = model.usesMultiColumnLayout(for: options)
        let width = model.menuWidth(for: options)
        let usageHeader: NSView? = wide ? ClaudeUsagePanelView(model: model, width: width) : nil
        let header = ClaudeSectionView(model: model, width: width, options: options, showsUsageSection: !wide)
        let content = header.buildContentViews()
        let pad: CGFloat = 10
        let usageH = usageHeader?.frame.height ?? 0
        let totalHeight = usageH + header.frame.height + content.reduce(0) { $0 + $1.frame.height } + pad * 2
        let bounds = NSRect(x: 0, y: 0, width: width + pad * 2, height: totalHeight)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        let container = NSView(frame: bounds)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.155, alpha: 1).cgColor

        var y = bounds.height - pad
        if let usageHeader {
            y -= usageHeader.frame.height
            usageHeader.frame.origin = NSPoint(x: pad, y: y)
            container.addSubview(usageHeader)
        }
        y -= header.frame.height
        header.frame.origin = NSPoint(x: pad, y: y)
        container.addSubview(header)
        for view in content {
            y -= view.frame.height
            view.frame.origin = NSPoint(x: pad, y: y)
            container.addSubview(view)
        }

        window.contentView = container
        container.layoutSubtreeIfNeeded()
        container.display()
        guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { throw CocoaError(.fileWriteUnknown) }
        container.cacheDisplay(in: container.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    /// The Agents window with the same rows, drawn without showing it.
    static func writeWindow(_ model: ClaudeSectionModel, details: Bool = false, to url: URL) throws {
        let panel = AgentsPanel(initialModel: model, rememberingAutosave: false)
        panel.store.options.showAllDetails = details
        panel.setContentSize(NSSize(width: 1_180, height: 620))
        panel.attachContentIfNeeded()
        guard let content = panel.contentView else { throw CocoaError(.fileWriteUnknown) }
        content.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw CocoaError(.fileWriteUnknown) }
        content.cacheDisplay(in: content.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    /// Warm, a background session waiting for input, about to expire, cold,
    /// an auto-fix PR whose CI fails, a standalone agy chat, a detached warm agy worker (<1h)),
    /// and a detached cold agy worker (1h+).
    static func samples(now: Date, telemetry: ClaudeTelemetrySnapshot) -> ClaudeSectionModel {
        func session(
            _ pid: Int32, _ name: String, _ cwd: String, _ status: ClaudeSession.Status, hours: Double,
            kind: String = "interactive", waitingFor: String? = nil
        ) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: String(format: "00000000-0000-4000-8000-%012d", pid), name: name, kind: kind, status: status, cwd: cwd,
                          startedAt: now.addingTimeInterval(-hours * 3_600), updatedAt: now, version: "2.1.292",
                          waitingFor: waitingFor)
        }
        func cache(ttl: TimeInterval, ago: TimeInterval, requests: Int, misses: Int = 0, repaid: Int = 0,
                   cause: PromptCache.MissCause? = nil, hit: Double, prompt: Int) -> PromptCache {
            PromptCache(ttl: ttl, lastRequestAt: now.addingTimeInterval(-ago), requests: requests, misses: misses,
                        missRecacheTokens: repaid, lastMissAt: misses > 0 ? now.addingTimeInterval(-ago - 900) : nil,
                        lastMissCause: cause, hitRatio: hit, recacheTokens: prompt, version: "2.1.292")
        }
        let home = "/Users/example"
        let warm = session(41_001, "Sessions view", home + "/RiderProjects/vitals", .busy, hours: 1)
        let waiting = session(41_005, "Nightly analyzer run", home + "/RiderProjects/nami", .waiting, hours: 2,
                              kind: "bg", waitingFor: "input needed")
        let expiring = session(41_002, "Rename the interfaces", home + "/RiderProjects/RefTrace", .idle, hours: 5)
        let cold = session(41_003, "Review notes", home + "/RiderProjects/example", .idle, hours: 16)
        let failing = session(41_004, "Migrate the build paths", home + "/RiderProjects/example", .idle, hours: 16)
        let coldCache = cache(ttl: 3_600, ago: 3 * 3_600, requests: 212, misses: 2, repaid: 1_300_000, cause: .expired, hit: 0.94, prompt: 912_000)
        let neon = GeminiSession(
            environment: .antigravity, sessionId: "0a1b2c3d-0000-4000-8000-000000000000", pid: 41_006,
            title: "Review today's commits", model: "gemini-4-neon-xhigh", status: .idle, cwd: home + "/RiderProjects/vitals",
            lastActiveAt: now.addingTimeInterval(-34 * 60), lastContext: 392_000,
            cache: ImplicitCache(lastRequestAt: now.addingTimeInterval(-34 * 60), requests: 185, misses: 3,
                                 missRepaidTokens: 1_100_000, hitRatio: 0.96, recacheTokens: 392_000,
                                 compactions: 1, lastHitRatio: 0.98)
        )
        let detachedWarm = GeminiSession(
            environment: .antigravity, sessionId: "11111111-2222-4333-8444-555555555555", pid: 41_099,
            title: "Background skill check", model: "gemini-4-neon-xhigh", status: .idle, cwd: home + "/RiderProjects",
            lastActiveAt: now.addingTimeInterval(-18 * 60), lastContext: 135_000,
            cache: ImplicitCache(lastRequestAt: now.addingTimeInterval(-18 * 60), requests: 14, misses: 0,
                                 hitRatio: 0.93, recacheTokens: 135_000),
            isSharedServer: true, isDetached: true
        )
        let detachedCold = GeminiSession(
            environment: .antigravity, sessionId: "22222222-3333-4444-8555-666666666666", pid: 41_099,
            title: "Stale detached refactor", model: "gemini-4-helium-high", status: .idle, cwd: home + "/RiderProjects/nami",
            lastActiveAt: now.addingTimeInterval(-78 * 60), lastContext: 220_000,
            cache: ImplicitCache(lastRequestAt: now.addingTimeInterval(-78 * 60), requests: 40, misses: 1,
                                 hitRatio: 0.91, recacheTokens: 220_000),
            isSharedServer: true, isDetached: true
        )
        let geminiWeb = GeminiSession(
            environment: .geminiApp, sessionId: "deadbeef12345678",
            title: "Design 4-lane layout", status: .open,
            url: "https://gemini.google.com/app/deadbeef12345678",
            browser: "Chrome", isActiveTab: true, lastActiveAt: now.addingTimeInterval(-120)
        )
        let claudeWebPeer = AgentMailPeer(
            name: "cloud-opus-review-4r8t", label: "opus-review-4r8t", harness: "cloud",
            session: "opus-review-4r8t", live: true, cwd: "",
            via: "claude.ai", lastCallAt: now.addingTimeInterval(-300),
            unreadCount: 2, openRequests: 1
        )
        let geminiWebPeer = AgentMailPeer(
            name: "cloud-neon-web-7k2p", label: "neon-web-7k2p", harness: "cloud",
            session: "neon-web-7k2p", live: true, cwd: "",
            via: "gemini-web", lastCallAt: now.addingTimeInterval(-90)
        )
        // Everyone is in the mail roster but `unlisted`. The background session reports
        // to the first one, which also gave a worker its order, and the detached chats are helpers without one.
        let unlisted = session(41_007, "Sort the example files", home + "/RiderProjects/example", .idle, hours: 0.02)
        let helper = session(41_008, "Another title", home + "/RiderProjects/vitals", .busy, hours: 0.5)
        func peer(_ session: String, _ address: String, _ harness: String = "claude", reportTo: String? = nil, chain: [String] = []) -> AgentMailPeer {
            AgentMailPeer(name: "\(harness)-example-\(address)", label: "Label of \(address)", harness: harness, session: session, live: true,
                          cwd: home + "/RiderProjects", address: address, aliases: ["earlier-\(address)"], reportTo: reportTo, chain: chain)
        }
        let localPeers = [
            peer(warm.sessionId, "localOrchestrator-01", chain: ["@localOrchestrator-01"]), peer(waiting.sessionId, "nightly-analyzer", reportTo: "@localOrchestrator-01"),
            peer(expiring.sessionId, "RefTrace-21"), peer(cold.sessionId, "example-6b"), peer(failing.sessionId, "example-build"),
            peer(helper.sessionId, "localWorker-02", chain: ["@localOrchestrator-01", "@localWorker-02"]), peer(neon.sessionId, "neon-review", "agy"),
            peer(detachedWarm.sessionId, "neon-skill-check", "agy"), peer(detachedCold.sessionId, "helium-refactor", "agy")
        ]
        let pr = BoundPullRequest(number: 700, repo: "example-org/example", branch: "bugfix/example-branch", baseRef: "develop")
        let sampleGeminiUsage = GeminiUsageSnapshot(
            usage: .available([
                GeminiUsageRow(id: "gemini-5h", label: "Gemini · 5-hour", fraction: 0.06, detail: "6% · resets 4h", utilization: 6),
                GeminiUsageRow(id: "gemini-weekly", label: "Gemini · Weekly", fraction: 0.76, detail: "76% · resets 3d", utilization: 76)
            ]),
            capturedAt: now
        )
        let model = ClaudeSectionModel(
            telemetry: telemetry,
            geminiUsage: sampleGeminiUsage,
            sessions: ClaudeSessionsSnapshot(sessions: [warm, waiting, expiring, cold, failing, unlisted, helper], capturedAt: now),
            now: now,
            burns: [
                warm.pid: SessionBurn(pid: warm.pid, name: warm.name, cwd: warm.cwd,
                                      counts: TokenCounts(calls: 10, cacheRead: 3_500_000), minutes: 15,
                                      title: "Track prompt cache changes in the menu"),
                expiring.pid: SessionBurn(pid: expiring.pid, name: expiring.name, cwd: expiring.cwd,
                                          counts: TokenCounts(), minutes: 15, lastContext: 180_000, asksUser: true)
            ],
            caches: [
                warm.pid: SessionCache(
                    main: cache(ttl: 3_600, ago: 22 * 60, requests: 48, hit: 0.91, prompt: 240_000),
                    subagents: [SubagentCache(id: "a1", label: "Explore desktop store",
                                              cache: cache(ttl: 300, ago: 170, requests: 12, hit: 0.84, prompt: 61_000))]
                ),
                expiring.pid: SessionCache(
                    main: cache(ttl: 3_600, ago: 52 * 60, requests: 30, misses: 1, repaid: 140_000, hit: 0.88, prompt: 180_000),
                    subagents: [SubagentCache(id: "a2", label: "Run the test target",
                                              cache: cache(ttl: 300, ago: 280, requests: 9, misses: 2, repaid: 180_000, cause: .expired, hit: 0.41, prompt: 92_000))]
                ),
                cold.pid: SessionCache(main: coldCache, hint: PromptCacheText.hint(coldCache, runningVersion: "2.1.292", instructionsEdited: false, now: now)),
                failing.pid: SessionCache(main: cache(ttl: 3_600, ago: 6 * 60, requests: 21, hit: 0.9, prompt: 150_000))
            ],
            autoFix: [
                failing.pid: AutoFixSession(
                    pid: failing.pid, localId: "local_sample", cliSessionId: failing.sessionId, pr: pr,
                    activity: AutoFixActivity(kinds: ["CI failure"], at: now.addingTimeInterval(-9 * 60), pushed: "da8f1b6"),
                    status: PullRequestStatus(state: "OPEN", ci: .failing, failingChecks: ["build / ubuntu-latest"],
                                              reviewDecision: "REVIEW_REQUIRED", mergeable: "MERGEABLE", fetchedAt: now)
                )
            ],
            processes: [failing.pid: ProcessUsage(cpuPercent: 0.3, footprintBytes: 274_726_912)],
            gemini: [neon, detachedWarm, detachedCold, geminiWeb],
            peers: [claudeWebPeer, geminiWebPeer] + localPeers,
            transcripts: Dictionary(uniqueKeysWithValues: [warm, helper].map { session in
                let file = TranscriptLink(sessionId: session.sessionId, path: home + "/.claude/projects/example/\(session.sessionId).jsonl",
                                          firstSeenAt: now, isCurrent: true)
                return ("claude:\(session.pid)", AgentTranscriptGroup(entityKey: "claude:\(session.pid)", files: [file]))
            }),
            starters: [helper.pid: .agent(warm.pid), unlisted.pid: .tmux]
        )
        return model
    }
}
