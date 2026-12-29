import Combine
import AppKit
import SQLite3
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
enum AgentMailPanelChecks {
    static func run() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agent-mail-fixture")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sys
        args = sys.argv[1:]
        root = pathlib.Path(__file__).parent
        if args == ["list", "--json", "--snapshot"]:
            # Two in a turn, one that mail wakes, one that reads it with its next turn, and one agent-mail can't reach.
            out = [dict(name=n, label=n.upper(), harness="claude", session=n, cwd="/work",
                        live=n in ("first","second","human"), reachable=n!="closed", parked=n=="parked")
                   for n in ("first","second","idle","parked","closed","human")]
            if (root/"hosted").exists():
                out.append(dict(name="cloud-chat", label="chat", harness="cloud", session="chat", cwd="", live=True))
        elif args == ["--human", "read", "--retain-replies"]:
            out = [{"from":"first","text":"Verify this result","reply_id":"request"}]
        elif args[:2] in (["--human","all"],["--human","send"],["--human","reply"]):
            assert sys.stdin.read() == "Test body"
            with (root/"sends").open("a") as f: f.write(json.dumps(args)+"\n")
            if args[-1] == "@second" and not (root/"retry").exists():
                print("fixture recipient became unavailable",file=sys.stderr)
                sys.exit(1)
            peers = ["first","second"] if args[1]=="all" else ["first" if args[1]=="reply" else args[-1].lstrip("@")]
            out = {"acceptedByLocalInbox":peers}
            if args[1]=="reply": out["inReplyTo"]=args[-1]
        else:
            sys.exit(2)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let signer = Signer()
        let model = AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory,
                                   database: MailDatabase(url: directory.appendingPathComponent("mail.sqlite")),
                                   sign: signer.sign)
        // A letter reaches the text and draws neither the page nor the agents' cards.
        var pageDraws = 0, textDraws = 0
        let watches = [model.objectWillChange.sink { pageDraws += 1 }, model.text.objectWillChange.sink { textDraws += 1 }]
        for letter in ["a", "ab", "abc"] { model.draft = letter }
        watches.forEach { $0.cancel() }
        guard pageDraws == 0, textDraws == 3, model.draft == "abc" else {
            throw CommandError.failure("Three letters drew the page \(pageDraws) times and the text \(textDraws) times.")
        }
        model.draft = ""
        let panel = AgentMailPanel(model: model, mail: noMail())
        guard panel.canBecomeKey, panel.contentView != nil else { throw CommandError.failure("Mail panel cannot accept input.") }
        model.refreshRoster()
        try wait { !model.listing }
        guard model.working.map(\.name) == ["first", "second"] else { throw CommandError.failure("Unexpected selectable addresses.") }
        try checkRecipientFilters(model)
        try checkWriteAboutMail(model)
        guard model.mode == .signed else { throw CommandError.failure("Send does not start as Alexander's own word.") }
        model.mode = .mail
        model.draft = "Test body"
        model.selection = ["first", "second"]
        model.requestReply = true
        model.send()
        try wait { !model.sending }
        guard model.selection == ["second"], model.draft == "Test body",
              model.delivery?.contains("@first") == true, model.delivery?.contains("unavailable") == true else {
            throw CommandError.failure("Partial delivery lost the draft or retained an already accepted recipient.")
        }
        try Data().write(to: directory.appendingPathComponent("retry"))
        model.send()
        try wait { !model.sending }
        model.toAll = true
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        model.readInbox()
        try wait { !model.reading }
        model.readInbox()
        try wait { !model.reading }
        guard model.inbox.count == 1 else { throw CommandError.failure("Tracked request duplicated on refresh.") }
        let own = noMail(), invented = MailQueueModel(
            store: MailQueueStore(url: URL(fileURLWithPath: "/var/empty/mail.sqlite")), isTestQueue: true)
        let pages = [AgentMailPanel(model: model, mail: own), AgentMailPanel(model: model, mail: invented)]
        guard pages.count == 2, own.inbox.count == 1, invented.inbox.isEmpty else {
            throw CommandError.failure("A test queue shows Alexander's own mail, or the real page does not.")
        }
        model.beginReply(model.inbox[0])
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        let lines = try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8)
            .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        guard lines == [
            ["--human", "send", "--request-reply", "--", "@first"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "send", "--request-reply", "--", "@first"],
            ["--human", "send", "--request-reply", "--", "@second"],
            ["--human", "reply", "--", "request"]
        ], model.inbox[0].answered, model.replyingTo == nil, model.draft.isEmpty else {
            throw CommandError.failure("Unexpected send, broadcast or reply behavior.")
        }
        guard signer.calls.isEmpty else { throw CommandError.failure("Peer mail asked for a signature.") }
        try checkSignedMail(model, signer: signer, directory: directory, sent: lines.count)
        try checkLapsedTick(model, signer: signer, directory: directory)
        panel.close()
        try checkDraftKept(executable: executable, directory: directory)
        try checkObservation(in: directory)
        try checkBridgeObservation(in: directory)
        try AgentQuestionChecks.run(directory: directory)
    }

    /// The window on an invented roster, dark and light, after one message to all: who can be reached and how,
    /// who is left out and why, and the receipt. The agents in it exist nowhere. Returns the names written.
    static func writePreviews(to folder: URL) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-message-agents-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("agent-mail-fixture")
        try #"""
        #!/usr/bin/python3
        import datetime, json, sys
        args = sys.argv[1:]
        def ago(minutes):
            then = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=minutes)
            return then.strftime("%Y-%m-%dT%H:%M:%SZ")
        def chat(name, address, harness="claude", **more):
            entry = dict(name=name, address=address, label=address, harness=harness, session=name,
                         cwd="/example/project", live=False, reachable=True)
            entry.update(more)
            return entry
        roster = [
            chat("claude-example-0a", "localOrchestrator-41", live=True),
            chat("claude-example-0b", "localWorker-42"),
            chat("claude-example-0c", "localOrchestrator-43", parked=True),
            chat("claude-example-0d", "localWorker-44", reachable=False),
            chat("neon-example-0e", "localWorker-45", harness="agy", live=True),
            chat("claude-example-0f", "localOrchestrator-46"),
            chat("neon-example-1a", "localOrchestrator-47", harness="agy"),
            chat("cloud-example-coordinator", "cloud-07", harness="cloud", reachable=False, cwd="", via="claude.ai", lastCallAt=ago(90)),
            chat("cloud-example-notes", "cloud-08", harness="cloud", reachable=False, cwd="", via="gemini-web", lastCallAt=ago(2900)),
            dict(name="human", label="human", harness="human", session="local", cwd="/example", live=True),
        ]
        states = {"claude-example-0a": "delivered", "claude-example-0b": "woke", "claude-example-0c": "parked", "neon-example-1a": "woke"}
        if args == ["list", "--json", "--snapshot"]:
            out = roster
        elif args == ["--human", "read", "--retain-replies"]:
            out = []
        elif args[:2] == ["--human", "send"]:
            name = args[-1].lstrip("@")
            out = {"acceptedByLocalInbox": [name], "state": states.get(name, "queuedForRelay")}
            if name.startswith("cloud-"): out["nudge"] = "none: no cloud session is known for this chat"
        else:
            sys.exit(2)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory)
        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let activity = AgentMailActivity(subagentSessions: ["neon-example-0e"], lastActive: [
            "claude-example-0a": ago(1), "claude-example-0b": ago(12), "claude-example-0c": ago(25),
            "claude-example-0d": ago(5), "neon-example-0e": ago(2), "claude-example-0f": ago(200), "neon-example-1a": ago(20),
            "cloud-example-coordinator": ago(90), "cloud-example-notes": ago(2900),
        ])
        model.refreshRoster()
        try wait { !model.listing && !model.peers.isEmpty }
        func session(_ id: String, _ pid: Int32, _ status: ClaudeSession.Status, _ title: String) -> ClaudeSession {
            ClaudeSession(pid: pid, sessionId: id, name: title, status: status, cwd: "/example/project", startedAt: ago(90), updatedAt: now, version: nil)
        }
        model.setSection(ClaudeSectionModel(
            telemetry: model.section.telemetry,
            sessions: ClaudeSessionsSnapshot(sessions: [
                session("claude-example-0a", 41, .busy, "Sort the example files"), session("claude-example-0b", 42, .idle, "Draw the example map"),
                session("claude-example-0c", 43, .idle, "Read the example notes"),
            ], capturedAt: now), now: now, gemini: [
                GeminiSession(environment: .antigravity, sessionId: "neon-example-1a", pid: 47, title: "px-example-with-a-longer-title",
                              model: "gemini-4-neon-xhigh", status: .idle, cwd: "/example/project", lastActiveAt: ago(234), lastContext: 160_000,
                              cache: ImplicitCache(lastRequestAt: ago(234), requests: 40, hitRatio: 0.9, recacheTokens: 160_000)),
            ], peers: model.peers))
        model.setActivity(activity)
        model.mode = .mail
        model.toAll = true
        model.draft = "Going to sleep. Work on without me and put what needs me on a Human line."
        model.send()
        try wait { !model.sending }
        model.draft = "Going to sleep. Work on without me and put what needs me on a Human line."
        // The page as it is on a working day: agents above, Alexander's own mail and the agents' below.
        let mail = MailQueueModel(store: MailQueueStore(url: try MailQueueFixture.write(to: directory.appendingPathComponent("mail"), numbered: true)),
                                  isTestQueue: true, hold: .zero)
        let panel = AgentMailPanel(model: model, mail: mail)
        panel.alphaValue = 0
        defer { panel.close() }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        panel.orderFrontRegardless()
        mail.onOpen()
        try wait { mail.loaded }
        let question = AgentMailModel.InboxRow(message: AgentMailMessage(from: "claude-example-0b", text: "Which sample shall I take?",
                                                                         replyID: "sample-request", inReplyTo: nil))
        mail.inbox = [question]
        mail.selection = question.selectionID
        var names: [String] = []
        for (name, appearance) in [("message-agents", NSAppearance.Name.darkAqua), ("message-agents-light", .aqua)] {
            panel.appearance = NSAppearance(named: appearance)
            panel.setContentSize(NSSize(width: 860, height: 900))
            settle(0.8)
            guard let content = panel.contentView,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { throw CocoaError(.fileWriteUnknown) }
            // The window's ground does not draw off screen; its colour is laid down first.
            if let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    NSRect(origin: .zero, size: rep.size).fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            }
            content.cacheDisplay(in: content.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: folder.appendingPathComponent("\(name).png"))
            names.append(name)
        }
        return names
    }

    /// Mail for a window that is checked for its message alone: there is no store, and nothing real is read.
    static func noMail() -> MailQueueModel {
        MailQueueModel(store: MailQueueStore(url: URL(fileURLWithPath: "/var/empty/mail.sqlite")))
    }

    /// Stands in for the Secure Enclave, whose prompt only Alexander can answer.
    final class Signer: @unchecked Sendable {
        var calls: [(text: String, recipients: [String])] = []
        var refuses = false
        func sign(text: String, recipients: [String]) async throws -> String {
            calls.append((text, recipients))
            if refuses { throw HumanKeyError.cancelled }
            return "PROOF\(calls.count)"
        }
    }

    /// "Me" signs once for all recipients before anything is sent, and sends nothing without the signature.
    private static func checkSignedMail(_ model: AgentMailModel, signer: Signer, directory: URL, sent: Int) throws {
        func lines() throws -> [[String]] {
            try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8)
                .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        }
        model.mode = .signed
        model.toAll = false
        model.requestReply = false
        model.selection = ["first", "second"]
        model.draft = "Test body"
        signer.refuses = true
        model.send()
        try wait { !model.sending }
        guard try lines().count == sent, model.draft == "Test body", model.selection == ["first", "second"],
              model.delivery == HumanKeyError.cancelled.localizedDescription else {
            throw CommandError.failure("Without a signature a message went out or the draft was lost.")
        }
        signer.refuses = false
        model.send()
        try wait { !model.sending }
        try Data().write(to: directory.appendingPathComponent("hosted"))
        model.refreshRoster()
        try wait { !model.listing }
        model.toAll = true
        model.requestReply = true
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        guard model.delivery == """
            Sent to 3 of 3.
            Waits at the relay for their next turn there, as peer mail only because the relay carries no signature: @cloud-chat.
            Accepted: @first, @second.
            Left out: @idle (no response seen), @parked (no response seen).
            """ else {
            throw CommandError.failure("A hosted chat, which gets no proof, was not named: \(model.delivery ?? "nothing")")
        }
        model.beginReply(model.inbox[0])
        model.draft = "Test body"
        model.send()
        try wait { !model.sending }
        let all = model.recipients.map(\.name)
        var expected = ["@first", "@second"].map { ["--human", "send", "--proof", "PROOF2", "--", $0] }
        expected += all.map { ["--human", "send", "--proof", "PROOF3", "--request-reply", "--", "@" + $0] }
        expected.append(["--human", "reply", "--proof", "PROOF4", "--", "request"])
        guard signer.calls.map(\.recipients) == [["first", "second"], ["first", "second"], all, ["first"]],
              signer.calls.allSatisfy({ $0.text == "Test body" }), all.contains("cloud-chat"),
              try Array(lines().dropFirst(sent)) == expected else {
            throw CommandError.failure("The signature did not cover exactly what was sent.")
        }
        let long = AgentMailModel.signReason(text: "Bitte pushen,\ndanke " + String(repeating: "x", count: 90), recipients: ["a", "b"])
        guard long == "send “Bitte pushen, danke " + String(repeating: "x", count: 40) + "…” to 2 agents as you",
              AgentMailModel.signReason(text: "Ja", recipients: ["a"]) == "send “Ja” to @a as you" else {
            throw CommandError.failure("The prompt does not say what is signed: \(long)")
        }
    }

    /// A tick can be older than the list. An agent that is out of reach by the time of Send gets nothing, loses its
    /// tick and is named in the receipt; when nobody ticked is left, nothing is signed or sent.
    private static func checkLapsedTick(_ model: AgentMailModel, signer: Signer, directory: URL) throws {
        func sends() throws -> Int {
            try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8).split(separator: "\n").count
        }
        let before = try sends()
        let signed = signer.calls.count
        model.mode = .signed
        model.toAll = false
        model.requestReply = false
        model.draft = "Test body"
        model.selection = ["closed"]
        model.send()
        try wait { !model.sending }
        guard try sends() == before, signer.calls.count == signed, model.selection.isEmpty, model.draft == "Test body",
              model.delivery == "No inbox accepted the message.\nLeft out: @closed (not reachable any more)." else {
            throw CommandError.failure("A tick on an agent out of reach was signed or sent: \(model.delivery ?? "nothing")")
        }
        model.mode = .mail
        model.selection = ["first", "closed"]
        model.send()
        try wait { !model.sending }
        guard try sends() == before + 1, model.selection.isEmpty, model.draft.isEmpty,
              model.delivery == "Accepted: @first.\nLeft out: @closed (not reachable any more)." else {
            throw CommandError.failure("One of two ticked agents was out of reach, and the other did not get the mail alone: \(model.delivery ?? "nothing")")
        }
    }

    /// What is begun in Compose is in a file half a second later, a new start of Vitals takes it over with its
    /// recipients, and sending it removes the file. A reply finds its request again, and the window that was open
    /// returns. On 2026-12-26 an update restarted Vitals while Alexander was typing, and the text was gone.
    private static func checkDraftKept(executable: URL, directory: URL) throws {
        let store = ComposeDraftStore(url: directory.appendingPathComponent("draft/message-draft.json"))
        func start() -> AgentMailModel {
            AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory, drafts: store)
        }
        func sends() throws -> [[String]] {
            try String(contentsOf: directory.appendingPathComponent("sends"), encoding: .utf8)
                .split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        }
        let recent = AgentMailActivity(lastActive: ["idle": Date().addingTimeInterval(-5 * 60)])
        let before = start()
        before.refreshRoster()
        try wait { !before.listing }
        before.setActivity(recent)
        before.mode = .mail
        before.requestReply = true
        before.skipSubagents = false
        before.selection = ["first", "idle"]
        before.draft = "Test body"
        let begun = ComposeDraft(text: "Test body", recipients: ["first", "idle"], requestReply: true,
                                 skipSubagents: false, signed: false)
        // Nothing asks for the file: typing writes it.
        try wait { store.load() != nil }
        guard store.load() == begun else {
            throw CommandError.failure("Typing did not put the draft with its recipients into its file: \(String(describing: store.load()))")
        }

        // The process ends here in a real restart. The new one knows no agent yet, then the agents, then what they did.
        let after = start()
        guard after.draft == "Test body", after.mode == .mail, after.requestReply, !after.skipSubagents, !after.toAll,
              after.selection.isEmpty, !after.canSend, after.composed == begun else {
            throw CommandError.failure("A new start did not take over the draft: \(after.composed)")
        }
        after.refreshRoster()
        try wait { !after.listing }
        guard after.selection == ["first"], after.composed == begun else {
            throw CommandError.failure("The tick of an agent that the list did not offer yet was dropped: \(after.selection) \(after.composed)")
        }
        after.setActivity(recent)
        guard after.selection == ["first", "idle"], after.canSend else {
            throw CommandError.failure("A tick did not come back when its agent was offered: \(after.selection)")
        }
        let sent = try sends().count
        after.send()
        try wait { !after.sending }
        guard after.draft.isEmpty, store.load() == nil, !FileManager.default.fileExists(atPath: store.url.path),
              try sends().dropFirst(sent) == [["--human", "send", "--request-reply", "--", "@first"],
                                               ["--human", "send", "--request-reply", "--", "@idle"]] else {
            throw CommandError.failure("The draft from before the restart did not go to its recipients, or stayed in its file once sent.")
        }
        guard start().draft.isEmpty else { throw CommandError.failure("A sent draft came back after another start.") }

        // A reply keeps its request and nobody else, though "All agents" was on before it.
        let replying = start()
        replying.readInbox()
        try wait { !replying.reading && !replying.inbox.isEmpty }
        replying.toAll = true
        replying.beginReply(replying.inbox[0])
        replying.draft = "Test body"
        replying.setPanelOpen(true)
        replying.setPanelOpen(false)    // closing the window writes at once
        guard store.load() == ComposeDraft(text: "Test body", replyID: "request") else {
            throw CommandError.failure("Closing the window did not keep the reply for its request alone: \(String(describing: store.load()))")
        }
        let resumed = start()
        guard resumed.draft == "Test body", !resumed.toAll, resumed.replyingTo == nil, !resumed.canSend else {
            throw CommandError.failure("A reply from before a restart could go out before its request was found.")
        }
        resumed.readInbox()
        try wait { !resumed.reading && resumed.replyingTo != nil }
        guard resumed.replyingTo?.message.replyID == "request", resumed.canSend else {
            throw CommandError.failure("A reply from before a restart did not find its request again.")
        }
        // A request that was answered or closed meanwhile leaves the text in Compose with nobody chosen.
        try store.save(ComposeDraft(text: "Test body", replyID: "closed-meanwhile"))
        let orphan = start()
        orphan.readInbox()
        try wait { !orphan.reading && orphan.composed.replyID == nil }
        guard orphan.replyingTo == nil, orphan.draft == "Test body", !orphan.canSend else {
            throw CommandError.failure("A reply whose request is gone chose a recipient by itself, or lost its text.")
        }
        orphan.draft = ""
        guard !FileManager.default.fileExists(atPath: store.url.path) else {
            throw CommandError.failure("Deleting the text left the draft in its file.")
        }

        // The window that was open returns after a restart, and a closed one stays closed. It takes the keyboard
        // back only where it had it and text stood in it: then the next keys go on in the text, at its end.
        guard let scratch = ScratchDefaults() else { throw CommandError.failure("The self-test could not create its settings.") }
        defer { scratch.remove() }
        func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3)) }
        AccessoryApplication.keyboardTurn()
        let shown = AgentMailPanel(model: orphan, mail: noMail(), remembering: scratch.defaults)
        shown.restoreIfLeftOpen(sinceLastKey: 60)
        guard !shown.isVisible else { throw CommandError.failure("Message agents appeared on start though it was never opened.") }
        shown.open()
        settle()
        guard shown.isKeyWindow else { throw CommandError.failure("Message agents did not get the keyboard when it was opened.") }
        // Whoever opens the window types at once: the letter goes into the message's text. On 2026-12-27 the
        // installed app had the window key after its button, and a letter typed then reached no text.
        guard let fresh = shown.firstResponder as? NSTextView else {
            throw CommandError.failure("Message agents opened without the keyboard in the message's text: \(String(describing: shown.firstResponder))")
        }
        fresh.insertText("k", replacementRange: fresh.selectedRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        guard orphan.draft == "k" else {
            throw CommandError.failure("A letter typed right after Message agents opened did not reach the message: \(orphan.draft)")
        }
        orphan.draft = ""
        // The process ends here in a real restart: no close() runs, and nothing takes the keyboard from the window.
        // It had the keyboard, but no text stood in it.
        let empty = AgentMailPanel(model: orphan, mail: noMail(), remembering: scratch.defaults)
        empty.restoreIfLeftOpen(sinceLastKey: 60)
        settle()
        guard empty.isVisible, !empty.isKeyWindow, shown.isKeyWindow, empty.contentView != nil else {
            throw CommandError.failure("Message agents did not return after a restart, or took the keyboard though no text was begun in it.")
        }
        empty.orderOut(nil)
        // Text stands in it, and it has the keyboard.
        try store.save(ComposeDraft(text: "Test body"))
        let typing = start()
        let typed = AgentMailPanel(model: typing, mail: noMail(), remembering: scratch.defaults)
        typed.restoreIfLeftOpen(sinceLastKey: 60)
        settle()
        guard typed.isKeyWindow, let editor = typed.firstResponder as? NSTextView, editor.string == "Test body",
              editor.selectedRange() == NSRange(location: 9, length: 0) else {
            throw CommandError.failure("A window somebody was typing in did not take the keyboard back into its text, at the end: \(String(describing: typed.firstResponder))")
        }
        // The keyboard stays in the text while the window fills: the agents and the inbox arrive after the
        // window is up. On 2026-12-26 the installed app had the window in front and key after a restart, and a
        // letter typed then reached Vitals and not the text.
        typing.refreshRoster()
        typing.readInbox()
        try wait { !typing.listing && !typing.reading }
        typing.setActivity(recent)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
        guard typed.isKeyWindow, let still = typed.firstResponder as? NSTextView else {
            throw CommandError.failure("The keyboard left the text of Message agents once the window had filled: \(String(describing: typed.firstResponder))")
        }
        still.insertText("!", replacementRange: still.selectedRange())
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        guard typing.draft == "Test body!" else {
            throw CommandError.failure("A letter typed after the restart did not go to the end of the text: \(typing.draft)")
        }
        typing.draft = "Test body"
        // Text stands in it and it had the keyboard, but a key went down somewhere three seconds ago: while
        // Vitals was away somebody went on typing in another app, and the window takes nothing from them.
        let busy = AgentMailPanel(model: typing, mail: noMail(), remembering: scratch.defaults)
        busy.restoreIfLeftOpen(sinceLastKey: 3)
        settle()
        guard busy.isVisible, !busy.isKeyWindow, typed.isKeyWindow else {
            throw CommandError.failure("A window that returned after a restart took the keyboard though a key had just gone to another app.")
        }
        busy.orderOut(nil)
        shown.orderOut(nil)
        // Text stands in it, but another window had the keyboard when Vitals ended.
        let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        other.makeKeyAndOrderFront(nil)
        settle()
        guard !typed.isKeyWindow else { throw CommandError.failure("Another window did not take the keyboard in the self-test.") }
        typed.orderOut(nil)
        let behind = AgentMailPanel(model: typing, mail: noMail(), remembering: scratch.defaults)
        behind.restoreIfLeftOpen(sinceLastKey: 60)
        settle()
        guard behind.isVisible, !behind.isKeyWindow, other.isKeyWindow else {
            throw CommandError.failure("A window with text that had no keyboard before the restart took it after.")
        }
        other.close()
        behind.close()
        let closed = AgentMailPanel(model: typing, mail: noMail(), remembering: scratch.defaults)
        closed.restoreIfLeftOpen(sinceLastKey: 60)
        guard !closed.isVisible else { throw CommandError.failure("A Message agents window that was closed returned after a restart.") }
        typing.draft = ""

        // The mark of the last key moves every two seconds at most.
        let mark = TypingMark(url: directory.appendingPathComponent("draft/last-key"))
        let watch = TypingWatch(mark: mark)
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        func marked(_ seconds: TimeInterval) -> Bool {
            mark.last.map { abs($0.timeIntervalSince(first) - seconds) < 0.001 } == true
        }
        watch.keyWentDown(at: first)
        guard marked(0) else { throw CommandError.failure("A key left no mark.") }
        watch.keyWentDown(at: first.addingTimeInterval(1.9))
        guard marked(0) else { throw CommandError.failure("Two keys within two seconds wrote the mark twice.") }
        watch.keyWentDown(at: first.addingTimeInterval(2))
        guard marked(2) else { throw CommandError.failure("A later key did not move the mark.") }
    }

    /// "All agents" lists every inbox but @human that agent-mail can deliver to; "Ignore subagents" drops agy child
    /// conversations, and "Ignore agents on this Mac without a response for 60 min or more" drops agents
    /// quiet for an hour or longer, or with no visible activity unless they are live. Whoever a filter drops, and
    /// whoever can't be reached though it was active within the hour, stands under "Left out" with the reason.
    /// A mail's **Message** button turns the message to one agent. A quiet one is ticked with the filter still on, "All agents"
    /// leaves it out again, and a text that is begun stays.
    private static func checkWriteAboutMail(_ model: AgentMailModel) throws {
        guard let idle = model.peers.first(where: { $0.name == "idle" }),
              let first = model.peers.first(where: { $0.name == "first" }) else {
            throw CommandError.failure("The invented roster lost its agents.")
        }
        model.write(to: idle, beginning: "About a mail:\n\n")
        guard model.selection == ["idle"], model.skipQuiet, model.draft == "About a mail:\n\n",
              !model.canSend, model.contact?.name == "idle", model.contact?.state == .wakes else {
            throw CommandError.failure("Compose did not open for the quiet agent of a mail: \(model.selection) \(String(describing: model.contact)).")
        }
        // Nothing was typed: the next mail takes its place.
        model.write(to: first, beginning: "About another mail:\n\n")
        guard model.selection == ["first"], model.draft == "About another mail:\n\n", model.contact?.state == .works else {
            throw CommandError.failure("An untouched line about a mail was kept for the next one.")
        }
        model.write(to: idle, beginning: "About a mail:\n\n")
        model.draft += "Please answer."
        guard model.canSend else { throw CommandError.failure("A text about a mail can't be sent.") }
        model.write(to: first, beginning: "About another mail:\n\n")
        guard model.selection == ["first"], model.draft.hasSuffix("Please answer."), model.delivery != nil else {
            throw CommandError.failure("A text that was begun was replaced, or the agent whose button was pressed is not the one ticked: \(model.selection)")
        }
        model.write(to: idle, beginning: "About a mail:\n\n")
        model.toAll = true
        guard !model.recipients.contains(where: { $0.name == "idle" }), model.contact == nil else {
            throw CommandError.failure("All agents would wake the quiet agent of a mail.")
        }
        model.toAll = false
        model.draft = ""
        model.write(to: nil, beginning: "About an invented mail:\n\n")
        guard model.selection.isEmpty, !model.canSend else {
            throw CommandError.failure("A mail of the test queue ticked an agent.")
        }
        model.draft = ""
        guard model.delivery == nil else { throw CommandError.failure("The line about an invented mail outlives its text.") }
        // A whole message can go out as it is, once somebody is ticked.
        model.write(to: nil, beginning: "Read these lists.", whole: true, nobody: "Nobody is warm.")
        guard model.delivery == "Nobody is warm.", !model.canSend else {
            throw CommandError.failure("A message without an agent can be sent, or does not say why nobody is ticked.")
        }
        model.selection = ["first"]
        guard model.canSend else { throw CommandError.failure("A whole message can't be sent as it is.") }
        // Message on a card: that agent alone, no reply asked for, and a text somebody began stays.
        model.requestReply = true
        model.write(to: model.peers.first { $0.name == "second" }, beginning: AgentMailModel.keepWarm, whole: true, asksReply: false)
        guard model.selection == ["second"], model.draft == AgentMailModel.keepWarm, !model.requestReply, model.canSend else {
            throw CommandError.failure("Message on a card ticks \(model.selection) with “\(model.draft)”.")
        }
        model.draft = "My own words"
        model.write(to: model.peers.first { $0.name == "first" }, beginning: AgentMailModel.keepWarm, whole: true, asksReply: false)
        guard model.selection == ["first"], model.draft == "My own words" else {
            throw CommandError.failure("Message on a card took a text that was begun, or did not tick its agent: \(model.selection)")
        }
        model.selection = []
        model.draft = ""
        guard model.selection.isEmpty, !model.recipients.contains(where: { $0.name == "idle" }) else {
            throw CommandError.failure("The agent of a mail stayed chosen after its text was gone.")
        }
    }

    private static func checkRecipientFilters(_ model: AgentMailModel) throws {
        func names() -> [String] { model.recipients.map(\.name) }
        func leftOut() -> [String] { model.audience.leftOut.map { "\($0.peer.name): \($0.reason(now: .now))" } }
        guard model.skipSubagents, model.skipQuiet, names() == ["first", "second"],
              leftOut() == ["idle: no response seen", "parked: no response seen"] else {
            throw CommandError.failure("All agents did not start with both filters on, or did not say whom they leave out: \(names()) \(leftOut())")
        }
        model.skipQuiet = false
        guard names() == ["first", "second", "idle", "parked"], leftOut().isEmpty else {
            throw CommandError.failure("Without the quiet filter, a reachable idle agent was missing, or @human or an agent that agent-mail can't reach was offered: \(names()) \(leftOut())")
        }
        model.skipQuiet = true
        let now = Date()
        model.setActivity(AgentMailActivity(subagentSessions: ["second"],
                                            lastActive: ["first": now.addingTimeInterval(-60 * 60),
                                                         "closed": now.addingTimeInterval(-5 * 60)]))
        guard names().isEmpty,
              leftOut() == ["first: quiet for 60 min", "second: subagent",
                            "closed: idle, and agent-mail has closed its address",
                            "idle: no response seen", "parked: no response seen"] else {
            throw CommandError.failure("A subagent or an agent quiet for 60 minutes was listed, or an agent out of reach was not named: \(names()) \(leftOut())")
        }
        model.skipSubagents = false
        model.setActivity(AgentMailActivity(subagentSessions: ["second"],
                                            lastActive: ["first": now.addingTimeInterval(-59 * 60),
                                                         "idle": now.addingTimeInterval(-5 * 60)]))
        guard names() == ["first", "second", "idle"] else {
            throw CommandError.failure("Recent activity did not keep an idle agent, or a subagent stayed hidden.")
        }
        model.skipSubagents = true
        model.setActivity(AgentMailActivity())
        guard names() == ["first", "second"] else { throw CommandError.failure("Filters did not reset.") }
    }

    private static func checkObservation(in directory: URL) throws {
        let executable = directory.appendingPathComponent("observer-fixture")
        let db = directory.appendingPathComponent("state/mail.sqlite")
        try #"""
        #!/usr/bin/python3
        import json, pathlib, sqlite3, sys, time
        root = pathlib.Path(__file__).parent
        file = root / "state/mail.sqlite"
        args = sys.argv[1:]
        with (root/"calls").open("a") as f: f.write(json.dumps(args)+"\n")
        assert args in (["list","--json","--snapshot"], ["--human","read","--retain-replies"])
        out = []
        if file.exists():
            with sqlite3.connect(file) as conn:
                if args[0] == "list":
                    role = conn.execute("SELECT role FROM names").fetchone()
                    out = [dict(name=n,label=n,harness=i.split(":")[0],session=i.split(":")[1],cwd="/work",
                                live=bool(active and until>time.time()),address="local"+role[0]+"-45")
                           for i, n, active, until in conn.execute("SELECT id,name,active,until FROM peers ORDER BY name")]
                else:
                    conn.execute("UPDATE peers SET heartbeat=heartbeat+1")
                    for n, sender, body, tag, reply in conn.execute(
                        "SELECT n,sender,body,tag,reply_to FROM mail WHERE recipient='human:local' ORDER BY seen,n"
                    ).fetchall():
                        msg = {"from":sender, "text":body}
                        if reply:
                            msg["reply_id"] = tag
                            conn.execute("UPDATE mail SET seen=1 WHERE n=?", (n,))
                        else:
                            conn.execute("DELETE FROM mail WHERE n=?", (n,))
                        out.append(msg)
        print(json.dumps(out))
        """#.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let model = AgentQuestionChecks.model(client: AgentMailClient(executable: executable), directory: directory, database: MailDatabase(url: db))
        let log = directory.appendingPathComponent("calls")
        func calls() -> Int { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count }
        func settle() throws {
            let until = Date().addingTimeInterval(0.45)
            try wait { Date() >= until }
        }
        func execute(_ path: URL, _ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(path.path, &connection) == SQLITE_OK else { throw CommandError.failure("Fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Fixture SQL failed: " + String(cString: sqlite3_errmsg(connection)))
            }
        }
        let schema = """
            CREATE TABLE peers(id TEXT, name TEXT, label TEXT, cwd TEXT, active, until, heartbeat INTEGER);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, sender TEXT, body TEXT, tag TEXT, reply_to TEXT, seen, timestamp);
            CREATE TABLE names(n INTEGER, id TEXT, role TEXT, boss TEXT DEFAULT '', held INTEGER DEFAULT 1);
            INSERT INTO peers VALUES('app:a','original','sample','/work',1,4000000000,0);
            INSERT INTO names(n,id,role) VALUES(45,'app:a','');
            """
        model.setMenuOpen(true)
        defer { model.setMenuOpen(false); model.setPanelOpen(false); model.setChecklistOpen(false) }
        try wait { calls() >= 2 && !model.reading && !model.listing }
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try execute(db, schema + """
            WITH RECURSIVE records(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM records WHERE i<14)
            INSERT INTO mail SELECT i,'human:local','sample','text-'||i,'t-'||i,
              CASE WHEN i<=10 THEN 'sender-id' END,i<=6,strftime('%s','now')+0 FROM records;
            """)
        try wait { model.inbox.count == 14 && model.peers.first?.name == "original" && !model.reading }
        guard Set(model.inbox.map { $0.message.text }).count == 14 else { throw CommandError.failure("Lost or duplicated a batch.") }

        model.setPanelOpen(true)
        model.setMenuOpen(false)
        try settle()
        let baseline = calls()
        try execute(db, "UPDATE peers SET heartbeat=heartbeat+1")
        try settle()
        guard calls() == baseline, model.inbox.count == 14 else {
            throw CommandError.failure("Heartbeat or inbox consumption launched helpers or duplicated pending requests.")
        }

        // Turns change who works with every prompt, and a subagent takes a number of its own: neither starts agent-mail.
        try execute(db, "UPDATE peers SET active=0")
        try wait { model.working.isEmpty }
        try execute(db, "UPDATE peers SET active=1")
        try wait { model.working.map(\.name) == ["original"] }
        try execute(db, "INSERT INTO names(n,id,role,boss) VALUES(46,'app:a/agent-1','Worker','app:a')")
        try settle()
        guard calls() == baseline else {
            throw CommandError.failure("A turn or a subagent launched agent-mail \(calls() - baseline) times.")
        }
        // A role stands in `names` alone, and only agent-mail knows what the chat is called with it.
        try execute(db, "UPDATE names SET role='Orchestrator' WHERE n=45")
        try wait { model.peers.first?.address == "localOrchestrator-45" && !model.listing }
        guard calls() == baseline + 1, model.peers.first?.live == true else {
            throw CommandError.failure("A new role launched agent-mail \(calls() - baseline) times, not once.")
        }
        let named = calls()

        // First shorten the distant lease, then renew it while it is still live.
        // From the renewal through expiry there are no database writes.
        let originalExpiry = Date().addingTimeInterval(1.6)
        try execute(db, "UPDATE peers SET until=\(originalExpiry.timeIntervalSince1970)")
        try settle()
        let renewedExpiry = originalExpiry.addingTimeInterval(1.5)
        try execute(db, "UPDATE peers SET until=\(renewedExpiry.timeIntervalSince1970)")
        try wait { Date() >= originalExpiry.addingTimeInterval(0.2) }
        guard model.working.map(\.name) == ["original"], calls() == named else {
            throw CommandError.failure("Renewal of a live peer caused a helper call or an early disappearance.")
        }
        try wait { model.working.isEmpty }
        guard Date() >= renewedExpiry, calls() == named, model.peers.first?.live == false else {
            throw CommandError.failure("Quiet lease expiry came early or launched agent-mail.")
        }

        let replacement = directory.appendingPathComponent("replacement.sqlite")
        try execute(replacement, schema + "UPDATE peers SET name='replacement';")
        _ = try FileManager.default.replaceItemAt(db, withItemAt: replacement)
        try wait { model.peers.first?.name == "replacement" }
        try execute(db, """
            INSERT INTO mail VALUES(15,'human:local','sample','after replace','new-tag',NULL,0,strftime('%s','now')+0)
            """)
        try wait { model.inbox.last?.message.text == "after replace" && !model.reading }
        // Hold the writer open so the committed changes stay in the WAL.
        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        guard sqlite3_open(db.path, &writer) == SQLITE_OK,
              sqlite3_exec(writer, "PRAGMA journal_mode=WAL", nil, nil, nil) == SQLITE_OK else {
            throw CommandError.failure("Could not start WAL fixture.")
        }
        try execute(db, "UPDATE peers SET name='wal'")
        try wait { model.peers.first?.name == "wal" && !model.listing }
        let closingExpiry = Date().addingTimeInterval(1.2)
        try execute(db, "UPDATE peers SET name='second-wal', until=\(closingExpiry.timeIntervalSince1970)")
        try wait { model.peers.first?.name == "second-wal" && !model.listing }
        model.setChecklistOpen(true)
        model.setPanelOpen(false)
        try settle()
        try execute(db, "UPDATE peers SET name='checklist-only'")
        try wait { model.peers.first?.name == "checklist-only" && !model.listing }
        model.setChecklistOpen(false)
        try settle()
        let stopped = calls()
        try execute(db, "UPDATE peers SET name='closed'")
        try wait { Date() >= closingExpiry.addingTimeInterval(0.3) }
        guard calls() == stopped else { throw CommandError.failure("Mail observer outlived all three surfaces.") }

        // At the pace of the app: a new name shows within 3 s, right after another, while turns alone
        // do not run agent-mail each time.
        let paced = AgentMailModel(client: AgentMailClient(executable: executable), database: MailDatabase(url: db),
                                   questions: AgentQuestionsModel(client: AgentMailClient(executable: executable),
                                                                  storage: directory.appendingPathComponent("paced-polls.json"),
                                                                  projects: directory.appendingPathComponent("projects")),
                                   // So long that within a step only a changed name can be what asks agent-mail.
                                   rosterPause: .seconds(120))
        try execute(db, "UPDATE peers SET active=1,until=4000000000")
        paced.setAgentsOpen(true)
        defer { paced.setAgentsOpen(false) }
        try wait { !paced.peers.isEmpty && !paced.listing }
        for name in ["localWorker-02", "localWorker-03"] {
            let begun = Date()
            try execute(db, "UPDATE peers SET name='\(name)'")
            try wait { paced.peers.first?.name == name }
            guard Date().timeIntervalSince(begun) < 3 else { throw CommandError.failure("A new name took longer than 3 s to show.") }
        }
        // Many short helpers sign in and out: agent-mail is asked every 2 s at most.
        try settle()
        let beforeCrowd = calls()
        for number in 0..<20 {
            try execute(db, "UPDATE peers SET name='localWorker-\(number + 10)'")
            let until = Date().addingTimeInterval(0.1)
            try wait { Date() >= until }
        }
        guard calls() - beforeCrowd <= 2 else { throw CommandError.failure("20 names in 2 s ran agent-mail \(calls() - beforeCrowd) times.") }
        // Each of these changes the names and nothing else: a role that only
        // the table `names` knows, an order that gives the agent another orderer, and a sign-out. A number for a
        // subagent is no name in the mail list. A missing role hides nothing of the rest.
        try execute(db, "ALTER TABLE peers ADD COLUMN address TEXT NOT NULL DEFAULT ''; ALTER TABLE peers ADD COLUMN signed_out REAL NOT NULL DEFAULT 0")
        for (change, counts) in [("UPDATE names SET role='Orchestrator'", true), ("UPDATE names SET boss='claude:other'", true),
                                 ("UPDATE names SET role=NULL", true), ("UPDATE names SET boss='claude:third'", true),
                                 ("INSERT INTO names(n,id,role) SELECT 47,id || '/sub','Worker' FROM peers LIMIT 1", false), ("UPDATE peers SET signed_out=1", true)] {
            try settle()
            try wait { !paced.listing }
            let before = calls(), changed = Date()
            try execute(db, change)
            if counts {
                try wait { calls() > before }
                guard Date().timeIntervalSince(changed) < 3 else { throw CommandError.failure("'\(change)' took longer than 3 s to show.") }
            } else {
                let end = Date().addingTimeInterval(1.5)
                try wait { Date() >= end }
                guard calls() == before else { throw CommandError.failure("A subagent's number ran agent-mail.") }
            }
        }
        try settle()
        let beforeTurns = calls()
        for turn in 0..<8 {
            try execute(db, "UPDATE peers SET active=\(turn % 2)")
            let until = Date().addingTimeInterval(0.15)
            try wait { Date() >= until }
        }
        guard calls() == beforeTurns else {
            throw CommandError.failure("Eight turns in a second ran agent-mail \(calls() - beforeTurns) times.")
        }
    }

    private static func checkBridgeObservation(in directory: URL) throws {
        let db = directory.appendingPathComponent("bridge-state/mail.sqlite")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(db.path, &connection) == SQLITE_OK else { throw CommandError.failure("Bridge fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Bridge fixture SQL failed: " + String(cString: sqlite3_errmsg(connection))
                                           + " (\(sqlite3_extended_errcode(connection)))")
            }
        }
        // agent-mail keeps its store in WAL mode. With the default journal, which every write creates and deletes
        // beside the reader, GitHub's runner answered "disk I/O error" in two runs on 2026-12-23.
        try execute("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL);
            CREATE TABLE mail(n INTEGER PRIMARY KEY, recipient TEXT, state TEXT, msg_id TEXT, tag TEXT);
            CREATE TABLE notices(id TEXT PRIMARY KEY, synced INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE cancellations(request_id TEXT PRIMARY KEY);
            INSERT INTO peers VALUES('claude:a','a','a','/work',1,4000000000);
            """)

        var rosterCalls = 0
        var bridgeCalls = 0
        let observer = AgentMailObservation(
            database: MailDatabase(url: db),
            includeInbox: false,
            includeBridgeChanges: true,
            coalesce: .milliseconds(60),
            apart: .zero
        ) { roster, bridge in
            if roster != nil { rosterCalls += 1 }
            if bridge { bridgeCalls += 1 }
        }
        observer.start()
        defer { observer.stop() }
        try wait { rosterCalls == 1 }
        guard bridgeCalls == 0 else {
            throw CommandError.failure("Empty bridge state triggered a bridge drain on initial inspection.")
        }

        func settle() throws {
            let until = Date().addingTimeInterval(0.35)
            try wait { Date() >= until }
        }

        // Repeated waiter lease heartbeats must NOT trigger roster or bridge drains.
        for step in 1...4 {
            try execute("UPDATE peers SET until = 4000000000 + \(step * 2)")
            let pause = Date().addingTimeInterval(0.09)
            try wait { Date() >= pause }
        }
        try settle()
        guard rosterCalls == 1, bridgeCalls == 0 else {
            throw CommandError.failure("Peer lease heartbeats triggered bridge or roster drains (roster=\(rosterCalls), bridge=\(bridgeCalls)).")
        }

        // Unsynced notice wakes bridge; acking it back to empty must not trigger another drain.
        try execute("INSERT INTO notices(id, synced) VALUES('n1', 0)")
        try wait { bridgeCalls == 1 }
        try execute("UPDATE notices SET synced = 1 WHERE id = 'n1'")
        try settle()
        guard bridgeCalls == 1 else {
            throw CommandError.failure("Acking the last notice triggered a redundant bridge drain.")
        }

        // Outbound mail wakes bridge; promoting active -> outbound + msg_id and forwarding back
        // to empty must not trigger redundant drains.
        try execute("INSERT INTO mail(n, recipient, state, msg_id, tag) VALUES(1, 'cloud:opus', 'active', '', 'tag-1')")
        try wait { bridgeCalls == 2 }
        try execute("UPDATE mail SET state = 'outbound', msg_id = 'm1' WHERE n = 1")
        try settle()
        guard bridgeCalls == 2 else {
            throw CommandError.failure("Promoting a cloud mail row from active to outbound triggered a redundant bridge drain.")
        }
        try execute("UPDATE mail SET state = 'forwarded' WHERE n = 1")
        try settle()
        guard bridgeCalls == 2 else {
            throw CommandError.failure("Marking outbound mail forwarded triggered a redundant bridge drain.")
        }

        // Cancellation wakes bridge; subsequent lease heartbeats while non-empty must still be ignored.
        try execute("INSERT INTO cancellations(request_id) VALUES('req1')")
        try wait { bridgeCalls == 3 }
        try execute("UPDATE peers SET until = 4000000100")
        try settle()
        guard rosterCalls == 1, bridgeCalls == 3 else {
            throw CommandError.failure("Lease heartbeat while bridge was non-empty caused duplicate bridge drain.")
        }

        // A long message's row (state outbound_blob, 2026-12-11) wakes the bridge like any other.
        try execute("INSERT INTO mail(n, recipient, state, msg_id, tag) VALUES(2, 'cloud:opus', 'outbound_blob', 'm2', 'tag-2')")
        try wait { bridgeCalls == 4 }

        try checkIdlePeerLivenessObservation(in: directory)

        // Agents that write all the time: the readings keep their distance, and none is put off by the next write.
        var busy: [Date] = []
        let crowd = AgentMailObservation(database: MailDatabase(url: db), includeInbox: false, apart: .milliseconds(500)) { roster, _ in
            if roster != nil { busy.append(.now) }
        }
        crowd.start()
        defer { crowd.stop() }
        try wait { busy.count == 1 }
        let begun = Date()
        var turn = 0
        while Date().timeIntervalSince(begun) < 3 {
            turn += 1
            try execute("UPDATE peers SET name='turn-\(turn)'")
            let pause = Date().addingTimeInterval(0.03)
            try wait { Date() >= pause }
        }
        guard (3...7).contains(busy.count - 1) else {
            throw CommandError.failure("Three seconds of writes were read \(busy.count - 1) times, not about six times.")
        }
        // The last write is read as well.
        try execute("UPDATE peers SET name='last'")
        let count = busy.count
        try wait { busy.count > count }
    }

    private static func checkIdlePeerLivenessObservation(in directory: URL) throws {
        let db = directory.appendingPathComponent("idle-liveness/mail.sqlite")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        func execute(_ sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            guard sqlite3_open(db.path, &connection) == SQLITE_OK else { throw CommandError.failure("Idle fixture open failed.") }
            sqlite3_busy_timeout(connection, 3000)
            guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
                throw CommandError.failure("Idle fixture SQL failed: " + String(cString: sqlite3_errmsg(connection)))
            }
        }
        let now = Date().timeIntervalSince1970
        try execute("""
            CREATE TABLE peers(id TEXT PRIMARY KEY, name TEXT, label TEXT, cwd TEXT, active INTEGER, until REAL,
                               address TEXT DEFAULT '', ref TEXT DEFAULT '', oneshot INTEGER DEFAULT 0, signed_out REAL DEFAULT 0);
            CREATE TABLE waiters(id TEXT PRIMARY KEY, token TEXT, armed REAL, transcript TEXT DEFAULT '', pid INTEGER DEFAULT 0);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:idle-1', 'neon-nami-1', 'neon-nami-1', '/work', 0, \(now + 3600), 0, 0);
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('claude:idle-c', 'claude-work-1', 'claude-work-1', '/work', 0, \(now + 3600), 0, 0);
            """)

        var rosterCalls = 0
        var names = 0
        let observer = AgentMailObservation(
            database: MailDatabase(url: db),
            includeInbox: false,
            includeBridgeChanges: false,
            coalesce: .milliseconds(60),
            apart: .zero
        ) { roster, _ in
            if roster != nil { rosterCalls += 1 }
            if roster == .names { names += 1 }
        }
        func reachable(_ id: String) -> Bool? { observer.states?.first { $0.id == id }?.reachable }
        observer.start()
        defer { observer.stop() }
        try wait { rosterCalls == 1 }

        func settle() throws {
            let until = Date().addingTimeInterval(0.3)
            try wait { Date() >= until }
        }

        // Renewing an idle peer's lease must not cause spurious roster refreshes.
        try execute("UPDATE peers SET until = \(now + 3660) WHERE id = 'agy:idle-1'")
        try settle()
        guard rosterCalls == 1 else {
            throw CommandError.failure("Renewing an idle agy peer lease triggered a spurious roster refresh (\(rosterCalls)).")
        }

        // Lazy sign-out on an already-idle agy peer (active stays 0) must wake the roster watch.
        try execute("UPDATE peers SET until = \(now - 1), signed_out = \(now) WHERE id = 'agy:idle-1'")
        try wait { rosterCalls == 2 }

        // Waiter arm and release on an idle claude peer must each wake the roster watch.
        try execute("INSERT INTO waiters(id, token, armed) VALUES('claude:idle-c', 'tok-1', \(now))")
        try wait { rosterCalls == 3 }
        guard names == 2, reachable("claude:idle-c") == true, reachable("agy:idle-1") == false else {
            throw CommandError.failure("A chat that waits for mail counts as a new name, or does not count as reading mail.")
        }
        try execute("DELETE FROM waiters WHERE id = 'claude:idle-c'")
        try wait { rosterCalls == 4 }
        // A waiter whose process is gone reads nothing. No process has the highest number an Int32 holds.
        try execute("INSERT INTO waiters(id, token, armed, pid) VALUES('claude:idle-c', 'tok-2', \(now), \(Int32.max))")
        try settle()
        guard rosterCalls == 4, names == 2, reachable("claude:idle-c") == false else {
            throw CommandError.failure("A waiter without a process counts as reading mail.")
        }

        // Quiet lease expiry on an idle agy peer (no further writes) must wake the roster watch.
        let expiring = Date().timeIntervalSince1970 + 0.65
        try execute("""
            INSERT INTO peers(id, name, label, cwd, active, until, oneshot, signed_out)
            VALUES('agy:expiring', 'neon-exp', 'neon-exp', '/work', 0, \(expiring), 0, 0)
            """)
        try wait { rosterCalls == 5 }
        try wait { rosterCalls == 6 }
        guard Date().timeIntervalSince1970 >= expiring, names == 3, reachable("agy:expiring") == false else {
            throw CommandError.failure("Quiet idle lease expiry fired before the deadline or counts as a new name.")
        }
    }

    private static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(6)
        while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03)) }
        if !done() { throw CommandError.failure("Mail panel fixture timed out.") }
    }
}
