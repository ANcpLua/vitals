import Foundation
import VitalsClaude
import VitalsCore
import VitalsKernel

@MainActor
enum HostedAgentsChecks {
    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let token = directory.appendingPathComponent("token")
        let registry = directory.appendingPathComponent("keys.json")
        let endpoint = "ws://127.0.0.1:8080/link"
        try Data("test-only-token\n".utf8).write(to: token)
        try KeyRegisterStore.save(KeyRegister(keys: [
            KeyEntry(name: HostedAgentsConfiguration.keyName, storage: .file(path: token.path))
        ]), to: registry)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: token.path)
        guard HostedAgentsConfiguration.load(endpoint: endpoint, registry: registry) == nil else {
            throw CommandError.failure("The hosted link accepted a readable token file.")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: token.path)
        guard HostedAgentsConfiguration.load(endpoint: endpoint, registry: registry)?.token == "test-only-token",
              HostedAgentsConfiguration.load(endpoint: nil, registry: registry)?.url.absoluteString
                  == "wss://agents.otel.cc/link",
              HostedAgentsConfiguration.load(endpoint: endpoint, registry: directory.appendingPathComponent("missing")) == nil,
              HostedAgentsConfiguration.load(endpoint: "ws://example.com/link", registry: registry) == nil else {
            throw CommandError.failure("The hosted link misread its registry or allowed a cleartext remote URL.")
        }
        let passphrase = directory.appendingPathComponent("passphrase")
        try Data("test-only-passphrase\n".utf8).write(to: passphrase)
        try KeyRegisterStore.save(KeyRegister(keys: [
            KeyEntry(name: HostedAgentsConfiguration.keyName, storage: .file(path: token.path)),
            KeyEntry(name: HostedAgentsConfiguration.passphraseKeyName, storage: .file(path: passphrase.path))
        ]), to: registry)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: passphrase.path)
        guard HostedAgentsConfiguration.ownerPassphrase(registry: registry) == nil else {
            throw CommandError.failure("Copy relay passphrase accepted a readable passphrase file.")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: passphrase.path)
        guard HostedAgentsConfiguration.ownerPassphrase(registry: registry) == "test-only-passphrase",
              HostedAgentsConfiguration.load(endpoint: endpoint, registry: registry)?.token == "test-only-token" else {
            throw CommandError.failure("Copy relay passphrase misread the key registry.")
        }

        try checkSwitch(configuration: HostedAgentsConfiguration.load(endpoint: endpoint, registry: registry))
        try checkRules(in: directory.appendingPathComponent("rules-home"))

        let store = ChecklistStore(directory: directory.appendingPathComponent("checklists"))
        let list = try store.create(title: "Fixture", workspace: "/fixture", actor: .user)
        let input = Data("""
        {"type":"call","id":"d38b0595-a1a2-43dc-8d2d-df829e65569a","deadline_ms":0,
        "operation":{"name":"checklist_update","arguments":{"chat":"test","action":"add","list":"\(list.id)","item":"Marker"}}}
        """.utf8)
        let frame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: input)
        guard let call = frame.operation, let id = frame.id else {
            throw CommandError.failure("The relay protocol could not decode a checklist call.")
        }
        let mail = AgentMailClient()
        do {
            _ = try await call.run(store: store, mail: mail, deadline: .distantPast)
            throw CommandError.failure("An expired relay call changed the checklist.")
        } catch HostedAgentsProtocol.RelayError.expired {}
        let result = try await call.run(store: store, mail: mail, deadline: .now + 5)
        let response = try result.frame(id: id)
        let updated = try store.load(list.id)
        guard updated.items.count == 1, updated.items.first?.text == "Marker",
              updated.audit.last?.actor == ChecklistActor(name: "cloud-test", human: false),
              response.contains("\"status\":\"ok\""), response.contains(id.uuidString.lowercased()) else {
            throw CommandError.failure("The relay result or saved actor did not match the cloud call.")
        }
        // The relay hands every item field on to web chats, so the dates on the items stay on the Mac.
        let sent = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
        for copy in [sent?["checklist"], (sent?["result"] as? [String: Any])?["data"]].map({ $0 as? [String: Any] }) {
            guard (copy?["items"] as? [[String: Any]])?.map({ Set($0.keys) }) == [["id", "text", "done", "forHuman"]],
                  (copy?["audit"] as? [Any])?.count == updated.audit.count, updated.items[0].addedAt != nil else {
                throw CommandError.failure("A list for the relay has other item fields or lacks its activity.")
            }
        }
        // The call `mail_queue` names no inbox and has no arguments. It answers what the Mail queue
        // window lists, with the fields the relay passes on and no word of a mail.
        let queueStore = try MailQueueFixture.write(to: directory.appendingPathComponent("mail-queue"), numbered: true)
        let queueFrame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
        {"type":"call","id":"d38b0595-a1a2-43dc-8d2d-df829e65569a","deadline_ms":0,
        "operation":{"name":"mail_queue","arguments":{}}}
        """.utf8))
        guard let queueCall = queueFrame.operation, queueCall.name == .mailQueue else {
            throw CommandError.failure("The relay protocol could not decode the call mail_queue with empty arguments.")
        }
        do {
            _ = try await queueCall.run(store: store, mail: mail, deadline: .distantPast)
            throw CommandError.failure("An expired mail_queue call was answered.")
        } catch HostedAgentsProtocol.RelayError.expired {}
        let queueResponse = try await queueCall.run(store: store, mail: mail, deadline: .now + 5,
                                                    mailQueue: { try MailQueueCommand.relayData((queueStore, true)) })
            .frame(id: id)
        let queueResult = (try JSONSerialization.jsonObject(with: Data(queueResponse.utf8)) as? [String: Any])?["result"] as? [String: Any]
        let queueData = queueResult?["data"] as? [String: Any]
        let queueMails = (queueData?["groups"] as? [[String: Any]])?.flatMap { $0["mails"] as? [[String: Any]] ?? [] } ?? []
        guard queueResult?["status"] as? String == "ok", queueData?["testQueue"] as? Bool == true,
              queueData?["unread"] as? Int == 8, queueData?["summary"] as? String == "8 not read · 1 not answered · 2 held for you",
              queueMails.count == 10,
              queueMails.allSatisfy({ Set($0.keys) == ["id", "from", "to", "sentAt", "age", "tags", "state"] && $0["sentAt"] is String }),
              queueMails.contains(where: { ($0["from"] as? [String: Any])?["address"] as? String == "@localWorker-12" }),
              !queueResponse.contains("launcher spacing"), !queueResponse.contains("\"note\""), !queueResponse.contains("\"inbox\""),
              !queueResponse.contains(directory.path) else {
            throw CommandError.failure("The answer to mail_queue is not the window's list with the relay's fields and without mail text.")
        }
        // A Mac without a mail store says so in words that name no path.
        let absentStore = directory.appendingPathComponent("no-mail/mail.sqlite")
        do {
            _ = try await queueCall.run(store: store, mail: mail, deadline: .now + 5,
                                        mailQueue: { try MailQueueCommand.relayData((absentStore, true)) })
            throw CommandError.failure("A Mac without a mail store answered mail_queue with a list.")
        } catch let unread as MailQueueCommand.Unread {
            let told = try HostedAgentsProtocol.errorFrame(id: id, for: unread)
            guard unread.message == "agent-mail has no mail store yet", told.contains(unread.message),
                  !told.contains(directory.path) else {
                throw CommandError.failure("A missing mail store is not told to the relay in words without a path.")
            }
        }
        guard try HostedAgentsProtocol.snapshotFrame(checklists: [Any](), roster: [Any](), rules: [String: Any]())
            .contains("\"mail_queue\":true") else {
            throw CommandError.failure("The snapshot does not say that this Vitals takes the call mail_queue.")
        }
        // A hosted chat hands an item to the person and back; text in place of an item ID is refused.
        let marker = updated.items[0].id
        func assign(_ action: String, item: String) async throws -> WorkChecklist {
            let frame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
            {"type":"call","id":"d38b0595-a1a2-43dc-8d2d-df829e65569a","deadline_ms":0,
            "operation":{"name":"checklist_update","arguments":{"chat":"test","action":"\(action)","list":"\(list.id)","item":"\(item)"}}}
            """.utf8))
            _ = try await frame.operation?.run(store: store, mail: mail, deadline: .now + 5)
            return try store.load(list.id)
        }
        let handed = try await assign("assign_human", item: marker)
        guard handed.items[0].forHuman, handed.audit.last?.action == "assigned to human",
              handed.audit.last?.actor == ChecklistActor(name: "cloud-test", human: false),
              try store.waiting().map(\.item) == [marker] else {
            throw CommandError.failure("A cloud call did not hand the item to the person.")
        }
        guard try await !assign("assign_agents", item: marker).items[0].forHuman else {
            throw CommandError.failure("A cloud call did not hand the item back to agents.")
        }
        do {
            _ = try await assign("assign_human", item: "Marker")
            throw CommandError.failure("A cloud call assigned an item by its text.")
        } catch HostedAgentsProtocol.RelayError.invalidArguments {}

        // A hosted chat says how much an item needs Alexander. Red without anything that waits is refused in words.
        guard try HostedAgentsProtocol.snapshotFrame(checklists: [Any](), roster: [Any](), rules: [String: Any]())
            .contains("\"checklist_ask\":true") else {
            throw CommandError.failure("The snapshot does not say that this Vitals takes ask.")
        }
        _ = try await assign("assign_human", item: marker)
        let build = try store.add("Build", to: list.id, actor: .user).items.last!.id
        func ask(_ fields: String) async throws -> ChecklistItem? {
            let operation = try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from: Data("""
            {"name":"checklist_update","arguments":{"chat":"test","action":"ask","list":"\(list.id)","item":"\(marker)","via":"claude.ai"\(fields)}}
            """.utf8))
            _ = try await operation.run(store: store, mail: mail, deadline: .now + 5)
            return try store.load(list.id).items.first { $0.id == marker }
        }
        do {
            _ = try await ask(",\"colour\":\"red\"")
            throw CommandError.failure("A cloud call made an item red without a reason.")
        } catch ChecklistError.redWithoutReason {}
        let asked = try await ask(",\"colour\":\"red\",\"blocks\":[\"\(build)\"],\"short\":\"Pick one\",\"minutes\":5")
        guard asked?.light?.colour == .red, asked?.light?.by == .hosted(chat: "test", via: "claude.ai"),
              asked?.blocks == [build], asked?.short == "Pick one", asked?.minutes == 5,
              try await ask(",\"short\":\"\"")?.short == nil else {
            throw CommandError.failure("A cloud call did not set the colour, the sentence or what waits.")
        }
        do {
            _ = try await ask("")
            throw CommandError.failure("An ask that says nothing was accepted.")
        } catch HostedAgentsProtocol.RelayError.invalidArguments {}
        _ = try await assign("assign_agents", item: marker)

        let helper = directory.appendingPathComponent("agent-mail")
        try Data("""
        #!/bin/sh
        set -eu
        test "$#" -eq 6
        test "$1" = "--cloud" && test "$2" = "test" && test "$3" = "send"
        test "$4" = "--request-reply" && test "$5" = "--" && test "$6" = "-fixture"
        test "$(cat)" = "--flag-shaped message"
        printf '{"acceptedByLocalInbox":["fixture"],"wakesIdleChat":"fixture"}'
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let receipt = try await AgentMailClient(executable: helper)
            .cloud(.send(to: "-fixture", text: "--flag-shaped message", requestReply: true), chat: "test", deadline: .now + 5)
        guard let json = try JSONSerialization.jsonObject(with: receipt) as? [String: Any],
              json["wakesIdleChat"] as? String == "fixture" else {
            throw CommandError.failure("Cloud mail did not preserve the agent-mail receipt.")
        }
        let urgentHelper = directory.appendingPathComponent("agent-mail-urgent")
        try Data("""
        #!/bin/sh
        set -eu
        test "$#" -eq 7
        test "$1" = "--cloud" && test "$2" = "test" && test "$3" = "send" && test "$4" = "--urgent"
        test "$5" = "--request-reply" && test "$6" = "--" && test "$7" = "@fixture"
        test "$(cat)" = "blocked"
        printf '{"acceptedByLocalInbox":["fixture"],"requestID":"urgent"}'
        """.utf8).write(to: urgentHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: urgentHelper.path)
        let urgentClient = AgentMailClient(executable: urgentHelper)
        _ = try await urgentClient.cloud(.send(to: "@fixture", text: "blocked", requestReply: true, urgent: true),
                                         chat: "test", deadline: .now + 5)
        do {
            _ = try await urgentClient.cloud(.send(to: "all", text: "blocked", requestReply: true, urgent: true),
                                             chat: "test", deadline: .now + 5)
            throw CommandError.failure("Cloud mail sent an urgent request to all.")
        } catch AgentMailError.failed {}
        // A broadcast carries the relay's key as its message ID, which the relay confirms (2026-12-21).
        let broadcastKey = UUID()
        let broadcastHelper = directory.appendingPathComponent("agent-mail-broadcast")
        try Data("""
        #!/bin/sh
        set -eu
        test "$#" -eq 5
        test "$1" = "--cloud" && test "$2" = "test" && test "$3" = "all"
        test "$4" = "--message-id" && test "$5" = "\(broadcastKey.uuidString.lowercased())"
        test "$(cat)" = "for all"
        printf '{"acceptedByLocalInbox":["fixture"]}'
        """.utf8).write(to: broadcastHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: broadcastHelper.path)
        _ = try await AgentMailClient(executable: broadcastHelper)
            .cloud(.send(to: "all", text: "for all", requestReply: false, key: broadcastKey),
                   chat: "test", deadline: .now + 5)
        // The relay's request ID reaches agent-mail as --request-id (item E, 2026-12-05).
        let requestID = "0123456789abcdef0123456789abcdef"
        let requestHelper = directory.appendingPathComponent("agent-mail-request-id")
        try Data("""
        #!/bin/sh
        set -eu
        case " $* " in
            *" --request-reply "*" --request-id \(requestID) -- @fixture "*) ;;
            *) exit 3 ;;
        esac
        printf '{"acceptedByLocalInbox":["fixture"],"requestID":"\(requestID)"}'
        """.utf8).write(to: requestHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: requestHelper.path)
        let queuedQuestion = try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from: Data("""
        {"name":"mail_send","arguments":{"chat":"test","to":"@fixture","text":"q","request_reply":true,"request_id":"\(requestID)","via":"claude.ai","key":"550e8400-e29b-41d4-a716-446655440003","queued":true}}
        """.utf8))
        let questionFrame = try await queuedQuestion
            .run(store: store, mail: AgentMailClient(executable: requestHelper), deadline: .now + 5)
            .frame(id: UUID())
        guard questionFrame.contains("\"requestID\":\"\(requestID)\"") else {
            throw CommandError.failure("The relay's request ID did not reach agent-mail: \(questionFrame)")
        }
        let badQuestion = try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from: Data("""
        {"name":"mail_send","arguments":{"chat":"test","to":"@fixture","text":"q","request_reply":true,"request_id":"550e8400-e29b-41d4-a716-446655440003","via":"claude.ai","queued":true}}
        """.utf8))
        do {
            _ = try await badQuestion.run(store: store, mail: AgentMailClient(executable: requestHelper), deadline: .now + 5)
            throw CommandError.failure("A request ID that is not 32 hex characters reached agent-mail.")
        } catch HostedAgentsProtocol.RelayError.invalidArguments {}
        try await checkColdWake(directory: directory, store: store, mail: mail)
        try await checkWait(directory: directory, store: store, id: id)
        try await checkV2ProtocolAndBridge(directory: directory)
        try await checkLongMail(directory: directory, store: store)
        try await checkHeartbeatDrain(directory: directory)
        try await checkRosterMirrorOnLazySignOut(directory: directory)
        try await checkRetract(directory: directory)
        try await checkHumanChecklistEvents(directory: directory)
        try await checkHostedChecklistWrites(directory: directory)
        try await checkHostedChecklistLink(directory: directory)
    }

    /// Long messages (2026-12-11): up to 262,144 bytes cross the relay; a mail body and a
    /// checklist item stay at 16,000. Synthetic helpers stand in for agent-mail.
    private static func checkLongMail(directory: URL, store: ChecklistStore) async throws {
        typealias Wire = HostedAgentsProtocol
        func object(_ frame: String) throws -> [String: Any] {
            guard let json = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any] else {
                throw CommandError.failure("A frame is not a JSON object: \(frame.prefix(200))")
            }
            return json
        }

        // The snapshot tells the relay the longest hosted text this Vitals takes.
        let snapshot = try object(Wire.snapshotFrame(checklists: [Any](), roster: [Any](), rules: [Any]()))
        guard snapshot["type"] as? String == "snapshot", snapshot["version"] as? Int == 2,
              snapshot["blob_max"] as? Int == 262_144, Wire.blobMax == 262_144 else {
            throw CommandError.failure("The snapshot does not name blob_max 262144: \(snapshot)")
        }

        // The frame with every checklist says what encoding all of them says, and encodes only what changed.
        let agent = ChecklistActor(name: "Test agent", human: false)
        var lists = try (1...4).map { try WorkChecklist(title: "List \($0) \"ä/b\"", workspace: "/example", actor: agent) }
        var frame = Wire.ChecklistsFrame()
        for change in 0..<3 {
            if change > 0 { try lists[change].add("Step \(change)", actor: agent) }
            if change == 2 { lists.remove(at: 0) }
            let whole = try object(Wire.encode("checklists", fields: ["checklists": Wire.json(lists.map(Wire.mirror))]))
            guard try object(frame.text(lists)) as NSDictionary == whole as NSDictionary, frame.encodings == 4 + change else {
                throw CommandError.failure("The checklists frame after \(change) changes differs, or encoded \(frame.encodings) lists.")
            }
        }
        guard try object(frame.text([]))["checklists"] as? [String] == [] else {
            throw CommandError.failure("The checklists frame without a list is not an empty one.")
        }

        // hosted_roster with and without the relay's blob_max (a relay before 2026-12-11 sends none).
        let inbox = #"{"name":"opus-web","address":"cloud-opus-web","via":"claude.ai","last_call_at":"2026-12-04T17:15:00Z"}"#
        let newRoster = try JSONDecoder().decode(Wire.Frame.self, from: Data(
            #"{"type":"hosted_roster","inboxes":[\#(inbox)],"blob_max":1000000}"#.utf8))
        let oldRoster = try JSONDecoder().decode(Wire.Frame.self, from: Data(
            #"{"type":"hosted_roster","inboxes":[\#(inbox)]}"#.utf8))
        guard newRoster.blobMax == 1_000_000, newRoster.inboxes?.count == 1,
              oldRoster.blobMax == nil, oldRoster.inboxes?.count == 1 else {
            throw CommandError.failure("hosted_roster blob_max did not decode as optional.")
        }

        // _sync-hosted entries carry the size both ends take, or no key at all.
        func entries(_ relay: Int?) throws -> [[String: Any]] {
            guard let list = try JSONSerialization.jsonObject(
                with: Wire.syncPayload(newRoster.inboxes ?? [], relayBlobMax: relay)) as? [[String: Any]],
                  list.count == 1 else { throw CommandError.failure("The sync payload is not one entry.") }
            return list
        }
        let capped = try entries(1_000_000)[0], smaller = try entries(100_000)[0], none = try entries(nil)[0]
        guard capped["blob_max"] as? Int == 262_144, smaller["blob_max"] as? Int == 100_000,
              none["blob_max"] == nil, none.count == 4,
              capped["name"] as? String == "opus-web", capped["address"] as? String == "cloud-opus-web",
              capped["via"] as? String == "claude.ai", capped["last_call_at"] as? String == "2026-12-04T17:15:00Z" else {
            throw CommandError.failure("The sync payload's blob_max is wrong: \(capped) \(smaller) \(none)")
        }

        // A long row goes out only to a relay that named a blob_max covering its text.
        let shortBody = "Spec\nLong message: 20 UTF-8 bytes, over the 16,000-byte mail limit. Read all of it with: agent-mail blob "
            + String(repeating: "a", count: 64)
        let longText = String(repeating: "ä", count: 10)  // 20 UTF-8 bytes, 10 characters
        let plain: [String: Any] = [
            "key": "550e8400-e29b-41d4-a716-446655440030", "kind": "message", "sender": "alice",
            "to_chat": "opus-web", "text": "hi", "thread": "550e8400-e29b-41d4-a716-446655440031", "hop": 0
        ]
        var long = plain
        long["text"] = shortBody
        long["blob"] = ["sha256": String(repeating: "a", count: 64), "text": longText]
        var nullBlob = plain
        nullBlob["blob"] = NSNull()
        guard Wire.mayDeliver(plain, relayBlobMax: nil), Wire.mayDeliver(nullBlob, relayBlobMax: nil),
              !Wire.mayDeliver(long, relayBlobMax: nil), !Wire.mayDeliver(long, relayBlobMax: 19),
              Wire.mayDeliver(long, relayBlobMax: 20), Wire.mayDeliver(long, relayBlobMax: 262_144) else {
            throw CommandError.failure("A long outbound row was sent to a relay that does not take it, or held back wrongly.")
        }

        // outbound_deliver copies the blob; text stays the short body.
        let withBlob = try object(Wire.outboundDeliverFrame(from: long))
        let blob = withBlob["blob"] as? [String: Any]
        guard withBlob["type"] as? String == "outbound_deliver", withBlob["text"] as? String == shortBody,
              blob?["sha256"] as? String == String(repeating: "a", count: 64), blob?["text"] as? String == longText,
              blob?.count == 2 else {
            throw CommandError.failure("outbound_deliver did not carry the blob beside the short body: \(withBlob)")
        }
        let withoutBlob = try object(Wire.outboundDeliverFrame(from: plain))
        let withNull = try object(Wire.outboundDeliverFrame(from: nullBlob))
        guard withoutBlob["blob"] == nil, withoutBlob["text"] as? String == "hi", withNull["blob"] == nil else {
            throw CommandError.failure("outbound_deliver named a blob for a row without one.")
        }
        // The worst case for escaping (control characters, six bytes each) still fits one frame.
        var widest = plain
        widest["blob"] = ["sha256": String(repeating: "b", count: 64),
                          "text": String(repeating: "\u{1}", count: Wire.blobMax)]
        let widestFrame = try Wire.outboundDeliverFrame(from: widest)
        guard widestFrame.utf8.count < 2 * 1024 * 1024, widestFrame.utf8.count < Wire.maxFrameBytes else {
            throw CommandError.failure("A blob of \(Wire.blobMax) bytes made a frame of \(widestFrame.utf8.count) bytes.")
        }

        // _outbound-list --blobs, and the plain list from an agent-mail that refuses the flag.
        let listLog = directory.appendingPathComponent("outbound-list.log")
        func listHelper(_ name: String, acceptsBlobs: Bool) throws -> AgentMailClient {
            let helper = directory.appendingPathComponent(name)
            try Data("""
            #!/bin/sh
            set -eu
            printf '%s %s\\n' "\(name)" "$*" >> "\(listLog.path)"
            test "$1" = "_outbound-list"
            if [ "$#" -eq 2 ]; then
                test "$2" = "--blobs"
                \(acceptsBlobs ? "" : "echo 'usage: agent-mail: unrecognized arguments: --blobs' >&2; exit 2")
                printf '[{"key":"k1","blob":{"sha256":"s","text":"t"}}]'
                exit 0
            fi
            test "$#" -eq 1
            printf '[{"key":"k1"}]'
            """.utf8).write(to: helper)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
            return AgentMailClient(executable: helper)
        }
        let newList = try await HostedAgentsLink.outboundRows(listHelper("agent-mail-new", acceptsBlobs: true))
        let oldList = try await HostedAgentsLink.outboundRows(listHelper("agent-mail-old", acceptsBlobs: false))
        let listCalls = (try? String(contentsOf: listLog, encoding: .utf8)) ?? ""
        guard String(decoding: newList, as: UTF8.self).contains("\"blob\""),
              String(decoding: oldList, as: UTF8.self) == #"[{"key":"k1"}]"#,
              listCalls == "agent-mail-new _outbound-list --blobs\nagent-mail-old _outbound-list --blobs\nagent-mail-old _outbound-list\n" else {
            throw CommandError.failure("The outbound list did not ask for blobs or fall back: \(listCalls)")
        }

        // mail_send and mail_reply take up to 262,144 bytes and hand all of it to agent-mail on stdin.
        let sizeHelper = directory.appendingPathComponent("agent-mail-size")
        try Data("""
        #!/bin/sh
        set -eu
        test "$1" = "--cloud" && test "$2" = "long"
        printf '{"state":"delivered","op":"%s","bytes":%s}' "$3" "$(wc -c | tr -d ' ')"
        """.utf8).write(to: sizeHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sizeHelper.path)
        let sizeMail = AgentMailClient(executable: sizeHelper)
        func call(_ name: String, text: String) throws -> Wire.Operation {
            var args: [String: Any] = ["chat": "long", "text": text, "queued": true]
            if name == "mail_send" { args["to"] = "@fixture" } else { args["reply_id"] = String(repeating: "c", count: 32) }
            return try JSONDecoder().decode(Wire.Operation.self, from:
                JSONSerialization.data(withJSONObject: ["name": name, "arguments": args]))
        }
        for name in ["mail_send", "mail_reply"] {
            let atLimit = try await call(name, text: String(repeating: "a", count: Wire.blobMax))
                .run(store: store, mail: sizeMail, deadline: .now + 10).frame(id: UUID())
            let op = name == "mail_send" ? "send" : "reply"
            guard atLimit.contains("\"bytes\":262144"), atLimit.contains("\"op\":\"\(op)\"") else {
                throw CommandError.failure("\(name) of 262,144 bytes did not reach agent-mail whole: \(atLimit.prefix(300))")
            }
            for text in [String(repeating: "a", count: Wire.blobMax + 1),
                         String(repeating: "ä", count: Wire.blobMax / 2) + "a",
                         "a\u{0}b", " \n "] {
                do {
                    _ = try await call(name, text: text).run(store: store, mail: sizeMail, deadline: .now + 10)
                    throw CommandError.failure("\(name) accepted a text of \(text.utf8.count) bytes or with NUL.")
                } catch Wire.RelayError.invalidArguments {}
            }
        }
        guard Wire.classifyError(Wire.RelayError.invalidArguments)
                == .init(code: "invalid_argument", retryable: false, message: Wire.RelayError.invalidArguments.rawValue) else {
            throw CommandError.failure("An oversized hosted text is not a non-retryable invalid_argument.")
        }

        // A checklist item stays at 16,000 bytes.
        let list = try store.create(title: "Long mail fixture", workspace: "/fixture", actor: .user)
        func addItem(_ text: String) throws -> Wire.Operation {
            try JSONDecoder().decode(Wire.Operation.self, from: JSONSerialization.data(withJSONObject: [
                "name": "checklist_update",
                "arguments": ["chat": "long", "list": list.id, "action": "add", "item": text]
            ]))
        }
        _ = try await addItem(String(repeating: "i", count: 16_000)).run(store: store, mail: sizeMail, deadline: .now + 5)
        do {
            _ = try await addItem(String(repeating: "i", count: 16_001)).run(store: store, mail: sizeMail, deadline: .now + 5)
            throw CommandError.failure("A checklist item over 16,000 bytes was added.")
        } catch Wire.RelayError.invalidArguments {}
        guard try store.load(list.id).items.count == 1 else {
            throw CommandError.failure("The checklist fixture does not hold exactly the item at the limit.")
        }
    }

    /// A send that would wake a cold session is refused with who is live; warm, live and
    /// non-Claude recipients and unknown addresses are left to agent-mail.
    private static func checkColdWake(directory: URL, store: ChecklistStore, mail: AgentMailClient) async throws {
        func peer(_ name: String, live: Bool, harness: String = "claude", session: String? = nil) -> AgentMailPeer {
            AgentMailPeer(name: name, label: name, harness: harness, session: session ?? name, live: live,
                          cwd: "/fixture/project", address: name)
        }
        let peers = [peer("cold", live: false), peer("warm", live: false), peer("busy", live: true),
                     peer("cloud-chat", live: false, harness: "cloud")]
        let states = ["cold": ColdWake.Cache(idle: 8_040, warm: false, recacheTokens: 567_000),
                      "warm": ColdWake.Cache(idle: 600, warm: true, recacheTokens: 90_000),
                      "cloud-chat": ColdWake.Cache(idle: 90_000, warm: false, recacheTokens: 1)]
        func refusal(_ address: String, among roster: [AgentMailPeer]) -> String? {
            ColdWake.refusal(to: address, peers: roster) { states[$0.name] }
        }
        guard let refused = refusal("@cold", among: peers),
              refused.hasPrefix("@cold has been idle for 2 h 14 min"), refused.contains("567k tokens"),
              refused.contains("Not sent. Live now: @busy."), refused.contains("wake_cold"),
              refusal("warm", among: peers) == nil, refusal("@busy", among: peers) == nil,
              refusal("cloud-chat", among: peers) == nil, refusal("@missing", among: peers) == nil,
              refusal("cold", among: [peers[0]])?.contains("No Claude Code session is live right now.") == true,
              ColdWake.duration(2_820) == "47 min" else {
            throw CommandError.failure("The cold-wake gate refused a warm or live session, or let a cold one through.")
        }

        // The state comes from the session's transcript: one request an hour and a half ago
        // in the one-hour bucket is cold, the same request ten minutes ago is warm.
        let home = ClaudeHome(root: directory.appendingPathComponent("claude"))
        let project = home.root.appendingPathComponent("projects/-fixture-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func transcript(_ session: String, last: Date) throws {
            let row = #"{"type":"assistant","isSidechain":false,"version":"2.1.335","timestamp":""#
                + stamp.string(from: last)
                + #"","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":2,"#
                + #""cache_read_input_tokens":0,"cache_creation_input_tokens":120000,"#
                + #""cache_creation":{"ephemeral_1h_input_tokens":120000,"ephemeral_5m_input_tokens":0}}}}"#
            try Data((row + "\n").utf8).write(to: project.appendingPathComponent(session + ".jsonl"))
        }
        try transcript("11111111-1111-4111-8111-111111111111", last: now.addingTimeInterval(-5_400))
        try transcript("22222222-2222-4222-8222-222222222222", last: now.addingTimeInterval(-600))
        let old = ColdWake.cache(of: peer("old", live: false, session: "11111111-1111-4111-8111-111111111111"),
                                 home: home, now: now)
        let fresh = ColdWake.cache(of: peer("fresh", live: false, session: "22222222-2222-4222-8222-222222222222"),
                                   home: home, now: now)
        guard old == ColdWake.Cache(idle: 5_400, warm: false, recacheTokens: 120_002),
              fresh == ColdWake.Cache(idle: 600, warm: true, recacheTokens: 120_002),
              ColdWake.cache(of: peer("gone", live: false, session: "33333333-3333-4333-8333-333333333333"),
                             home: home, now: now) == nil,
              ColdWake.cache(of: peer("escape", live: false, session: "../x"), home: home, now: now) == nil else {
            throw CommandError.failure("The cold-wake gate misread a transcript: \(String(describing: old)), \(String(describing: fresh)).")
        }

        // The override is for one named session, never for everyone.
        let everyone = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
        {"type":"call","id":"d38b0595-a1a2-43dc-8d2d-df829e65569a","deadline_ms":0,
        "operation":{"name":"mail_send","arguments":{"chat":"test","to":"all","text":"marker","wake_cold":true}}}
        """.utf8))
        guard everyone.operation?.arguments.wakeCold == true else {
            throw CommandError.failure("The relay protocol dropped wake_cold from a mail call.")
        }
        do {
            _ = try await everyone.operation?.run(store: store, mail: mail, deadline: .now + 5)
            throw CommandError.failure("A cloud call asked to wake every cold session at once.")
        } catch HostedAgentsProtocol.RelayError.invalidArguments {}
    }

    private final class LinkFixture: HostedAgentsLinkControl {
        var onStatus: ((Date?) -> Void)?
        private(set) var stopped = false
        func start(onStatus: @escaping (Date?) -> Void) { self.onStatus = onStatus }
        func stop() { stopped = true }
    }

    /// The relay gets the two installed instruction files as they are, and no file over its limit.
    private static func checkRules(in home: URL) throws {
        let files = FileManager.default
        let claude = home.appendingPathComponent(".claude/CLAUDE.md")
        let gemini = home.appendingPathComponent(".config/hosted-rules/gemini-web.md")
        guard HostedRules.read(home: home).frame.isEmpty,
              HostedRules.read(home: home).problems == [
                  "~/.claude/CLAUDE.md is missing or unreadable", "~/.config/hosted-rules/gemini-web.md is missing or unreadable",
              ], HostedRules.signature(home: home) == ["missing", "missing"] else {
            throw CommandError.failure("Missing rules files were not reported as missing.")
        }
        try files.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createDirectory(at: gemini.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = "# This Mac\n\nSynthetic rules, with ä and 規則.\n\n"
        try Data(text.utf8).write(to: claude)
        try Data(String(repeating: "x", count: HostedRules.limit).utf8).write(to: gemini)
        try Data("not one of the two files".utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
        try files.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        try Data("agy's file, no longer sent".utf8).write(to: home.appendingPathComponent(".gemini/GEMINI.md"))
        let both = HostedRules.read(home: home)
        guard both.problems.isEmpty, both.frame.count == 2,
              both.frame[0] == ["platform": "claude.ai", "text": text],
              both.frame[1]["platform"] == "gemini-web", both.frame[1]["text"]?.utf8.count == HostedRules.limit else {
            throw CommandError.failure("The rules frame changed a file or left one at the limit out.")
        }
        let before = HostedRules.signature(home: home)
        try Data(String(repeating: "x", count: HostedRules.limit + 1).utf8).write(to: gemini, options: .atomic)
        let oversized = HostedRules.read(home: home)
        guard HostedRules.signature(home: home) != before, oversized != both,
              oversized.frame == [["platform": "claude.ai", "text": text]],
              oversized.problems == ["~/.config/hosted-rules/gemini-web.md has 16001 bytes, over the relay's 16000"] else {
            throw CommandError.failure("A rules file over the relay's limit was pushed or not reported.")
        }
        try Data([0xFF, 0xFE, 0x00]).write(to: gemini)
        try Data(" \n".utf8).write(to: claude)
        guard HostedRules.read(home: home).frame.isEmpty,
              HostedRules.read(home: home).problems == [
                  "~/.claude/CLAUDE.md is empty", "~/.config/hosted-rules/gemini-web.md is not UTF-8 text",
              ] else {
            throw CommandError.failure("An empty or non-text rules file was pushed.")
        }
    }

    private static func checkSwitch(configuration: HostedAgentsConfiguration?) throws {
        guard let scratch = ScratchDefaults(), let configuration else {
            throw CommandError.failure("Could not make hosted agents switch fixtures.")
        }
        defer { scratch.remove() }
        let defaults = scratch.defaults
        var available: HostedAgentsConfiguration? = nil
        var links: [LinkFixture] = []
        let control = HostedAgentsControl(defaults: defaults, loadConfiguration: { available }, makeLink: { _ in
            let link = LinkFixture()
            links.append(link)
            return link
        })
        control.refresh()
        control.toggle()
        guard control.title == "Hosted agents · Not set up", !control.enabled, links.isEmpty else {
            throw CommandError.failure("Missing hosted agents setup was not reported.")
        }
        available = configuration
        control.refresh()
        guard control.title == "Hosted agents · Off", !control.enabled, links.isEmpty else {
            throw CommandError.failure("Hosted agents did not default to Off.")
        }
        control.toggle()
        guard control.title == "Hosted agents · Connecting",
              defaults.bool(forKey: HostedAgentsControl.enabledPreference), links.count == 1 else {
            throw CommandError.failure("Turning on hosted agents did not persist and start the link.")
        }
        let connected = Date(timeIntervalSince1970: 1_000_000)
        links[0].onStatus?(connected)
        guard control.state == .connected(connected),
              control.title.range(of: #"^Hosted agents · Connected since [0-9]{2}:[0-9]{2}$"#,
                                  options: .regularExpression) != nil else {
            throw CommandError.failure("Hosted agents did not show when the link connected.")
        }
        links[0].onStatus?(nil)
        guard control.state == .connecting else {
            throw CommandError.failure("Hosted agents did not show that the link was reconnecting.")
        }
        control.toggle()
        links[0].onStatus?(connected)
        guard control.state == .off, !defaults.bool(forKey: HostedAgentsControl.enabledPreference),
              links[0].stopped else {
            throw CommandError.failure("Turning off hosted agents did not close the link immediately.")
        }
        control.toggle()
        available = nil
        control.refresh()
        guard links.count == 2, links[1].stopped, control.state == .notSetUp else {
            throw CommandError.failure("Hosted agents kept a link after setup disappeared.")
        }
        control.toggle()
        guard !control.enabled else { throw CommandError.failure("Could not turn off an unconfigured link.") }
    }

    private static func checkWait(directory: URL, store: ChecklistStore, id: UUID) async throws {
        let helper = directory.appendingPathComponent("agent-mail-wait")
        let started = directory.appendingPathComponent("wait-started")
        try Data("""
        #!/bin/sh
        set -eu
        test "$#" -eq 5
        test "$1" = "--cloud"
        test "$3" = "wait"
        test "$4" = "--seconds"
        if [ "$2" = "cancel" ]; then
            touch "$(dirname "$0")/wait-started"
            exec /bin/sleep 30
        fi
        test "$2" = "test"
        printf '[{"from":"fixture","text":"wait %s","in_reply_to":"tracked"}]' "$5"
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let mail = AgentMailClient(executable: helper)

        func operation(_ seconds: Int?) throws -> HostedAgentsProtocol.Operation {
            var args: [String: Any] = ["chat": "test"]
            args["seconds"] = seconds
            return try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from:
                JSONSerialization.data(withJSONObject: ["name": "mail_wait", "arguments": args]))
        }
        for seconds in [nil, 1] {
            let result = try await operation(seconds).run(store: store, mail: mail, deadline: .now + 30)
            let frame = try result.frame(id: id)
            guard frame.contains("wait \(seconds ?? 25)"), frame.contains("in_reply_to") else {
                throw CommandError.failure("Hosted mail_wait did not return the inbox records.")
            }
        }
        do {
            _ = try await operation(26).run(store: store, mail: mail, deadline: .now + 30)
            throw CommandError.failure("Hosted mail_wait accepted more than 25 seconds.")
        } catch HostedAgentsProtocol.RelayError.invalidArguments {}
        do {
            _ = try await operation(nil).run(store: store, mail: mail, deadline: .now + 20)
            throw CommandError.failure("Hosted mail_wait started with too little time remaining.")
        } catch HostedAgentsProtocol.RelayError.expired {}

        let wait = Task { try await mail.cloud(.wait(seconds: 25), chat: "cancel", deadline: .now + 8) }
        defer { wait.cancel() }
        let startDeadline = ContinuousClock.now + .seconds(3)
        while !FileManager.default.fileExists(atPath: started.path), ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard FileManager.default.fileExists(atPath: started.path) else {
            throw CommandError.failure("The hosted mail_wait subprocess did not start.")
        }
        let cancelledAt = ContinuousClock.now
        wait.cancel()
        do {
            _ = try await wait.value
            throw CommandError.failure("A cancelled hosted mail_wait returned successfully.")
        } catch is CancellationError {
            guard ContinuousClock.now - cancelledAt < .seconds(3) else {
                throw CommandError.failure("A cancelled hosted mail_wait kept its process running.")
            }
        }
    }

    private static func checkV2ProtocolAndBridge(directory: URL) async throws {
        guard HostedAgentsProtocol.version == 2 else {
            throw CommandError.failure("HostedAgentsProtocol.version must be 2.")
        }

        // Decode all new Relay -> Mac v2 frames.
        let rosterFrame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
        {"type":"hosted_roster","inboxes":[{"name":"opus-web","address":"cloud-opus-web","via":"claude.ai","last_call_at":"2026-12-04T17:15:00Z"}]}
        """.utf8))
        guard rosterFrame.type == .hostedRoster, rosterFrame.inboxes?.count == 1,
              rosterFrame.inboxes?[0].via == "claude.ai" else {
            throw CommandError.failure("Failed to decode hosted_roster v2 frame.")
        }

        let ackFrame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
        {"type":"outbound_ack","key":"550e8400-e29b-41d4-a716-446655440000","status":"stored","error_code":null,"reason":null}
        """.utf8))
        guard ackFrame.type == .outboundAck, ackFrame.status == "stored" else {
            throw CommandError.failure("Failed to decode outbound_ack v2 frame.")
        }

        let cancelFrame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data("""
        {"type":"cancel_request","request_id":"0123456789abcdef0123456789abcdef","reason":"request expired"}
        """.utf8))
        guard cancelFrame.type == .cancelRequest, cancelFrame.requestID == "0123456789abcdef0123456789abcdef" else {
            throw CommandError.failure("Failed to decode cancel_request v2 frame.")
        }

        // Structured error classification.
        let hopErr = HostedAgentsProtocol.classifyError(AgentMailError.failed("agent-mail: hop limit: Alexander was told"))
        guard hopErr == .init(code: "hop_limit", retryable: false, message: "hop limit: Alexander was told"),
              HostedAgentsProtocol.classifyError(HostedAgentsProtocol.RelayError.expired).retryable,
              HostedAgentsProtocol.classifyError(AgentMailError.failed("agent-mail: delivery key already used for a different target or message")).code == "key_conflict" else {
            throw CommandError.failure("Structured error classification mismatch.")
        }

        // Cold-wake refusal on live hosted send returns status=ok + state=refused (never throws).
        let v2Store = ChecklistStore(directory: directory.appendingPathComponent("v2-checklists"))
        let rosterHelper = directory.appendingPathComponent("agent-mail-v2")
        let logFile = directory.appendingPathComponent("agent-mail-v2.log")
        try Data("""
        #!/bin/sh
        set -eu
        if [ "$1" = "list" ]; then
            printf '[{"name":"cold-peer","address":"cold-peer","ref":"abcdef","aliases":[],"label":"cold-peer","harness":"claude","session":"11111111-1111-4111-8111-111111111111","live":false,"cwd":"/repo"}]'
            exit 0
        fi
        printf '%s\\n' "$*" >> "\(logFile.path)"
        case "$1" in
            _held-release)
                printf '{"kind":"released","id":"%s","recipient":"cold-peer","note":"released by Alexander"}' "$2"
                ;;
            _held-drop)
                printf '{"kind":"dead_letter","dead":"dropped by Alexander","id":"%s","recipient":"cold-peer","preview":"hi"}' "$2"
                ;;
            _stopped-continue)
                printf '{"id":"%s","state":"delivered","hop":0,"released":"released by Alexander"}' "$2"
                ;;
            _stopped-dismiss)
                printf '{"id":"%s","dismissed":true}' "$2"
                ;;
            --cloud)
                if [ "$3" = "reply" ]; then
                    printf '{"id":"550e8400-e29b-41d4-a716-446655440000","state":"woke","recipient":"cold-peer","inReplyTo":"550e8400-e29b-41d4-a716-446655440001","acceptedByLocalInbox":["cold-peer"],"wakesIdleChat":"cold-peer"}'
                else
                    printf '{"id":"550e8400-e29b-41d4-a716-446655440000","state":"parked","recipient":"cold-peer","acceptedByLocalInbox":["cold-peer"]}'
                fi
                ;;
            *)
                printf '{}'
                ;;
        esac
        """.utf8).write(to: rosterHelper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rosterHelper.path)
        let v2Mail = AgentMailClient(executable: rosterHelper)
        let coldCache: @Sendable (AgentMailPeer) -> ColdWake.Cache? = { _ in
            ColdWake.Cache(idle: 7_200, warm: false, recacheTokens: 740_184)
        }
        let liveSend = try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from: Data("""
        {"name":"mail_send","arguments":{"chat":"opus","to":"@cold-peer","text":"hi","via":"claude.ai","key":"550e8400-e29b-41d4-a716-446655440000","queued":false}}
        """.utf8))
        let refusedResult = try await liveSend.run(store: v2Store, mail: v2Mail, deadline: .now + 5, cacheLookup: coldCache)
        let refusedFrame = try refusedResult.frame(id: UUID())
        guard refusedFrame.contains("\"status\":\"ok\""), refusedFrame.contains("\"state\":\"refused\"") else {
            throw CommandError.failure("Cold-wake refusal did not return ok+refused receipt: \(refusedFrame)")
        }

        // Hosted mail_reply accepts canonical UUID reply_id and attaches recacheTokens when waking cold target (A15).
        let uuidReply = try JSONDecoder().decode(HostedAgentsProtocol.Operation.self, from: Data("""
        {"name":"mail_reply","arguments":{"chat":"opus","reply_id":"550e8400-e29b-41d4-a716-446655440001","text":"done","via":"claude.ai","key":"550e8400-e29b-41d4-a716-446655440002","hop":1}}
        """.utf8))
        let replyResult = try await uuidReply.run(store: v2Store, mail: v2Mail, deadline: .now + 5, cacheLookup: coldCache)
        let replyFrame = try replyResult.frame(id: UUID())
        guard replyFrame.contains("\"recacheTokens\":740184") else {
            throw CommandError.failure("Hosted cold reply did not include recacheTokens: \(replyFrame)")
        }

        // Exact section 4.4 line formats.
        guard AgentMailBridge.heldLine(sender: "cloud-foo", via: "unknown", recipient: "bob", preview: "hello\nworld",
                                       idleSeconds: 5_400, recacheTokens: 740_184)
                == "Human: held mail from @cloud-foo (unknown) to @bob (idle 1 h 30 min, ~740k tokens): hello",
              AgentMailBridge.deadLetterLine(sender: "alice", recipient: "cloud-foo", reason: "inbox expired", preview: "ping")
                == "Human: dead letter from @alice to @cloud-foo, inbox expired: ping",
              AgentMailBridge.hopLimitLine(sender: "alice", recipient: "bob", preview: "loop")
                == "Human: continue hop-limit mail from @alice to @bob: loop" else {
            throw CommandError.failure("Special checklist line formats do not match section 4.4.")
        }

        // Bridge projection, deduplication, 0600 permissions, and human-only Release/Drop/Continue/Dismiss.
        let linkURL = directory.appendingPathComponent("agent-mail-links.json")
        let linkStore = AgentMailLinkStore(url: linkURL)
        let bridge = AgentMailBridge(store: v2Store, mail: v2Mail, linkStore: linkStore, workspace: directory.path)
        let heldNotice = AgentMailBridge.LocalNotice(
            id: "n-held-1", kind: "held", messageID: "550e8400-e29b-41d4-a716-446655440010",
            sender: "cloud-mystery", via: "unknown", recipient: "cold-peer",
            reason: nil, requestID: nil, preview: "check build", idleSeconds: 3600, recacheTokens: 120_000
        )
        try bridge.projectLocalNotices([heldNotice, heldNotice])
        let attrs = try FileManager.default.attributesOfItem(atPath: linkURL.path)
        guard (attrs[.posixPermissions] as? Int) == 0o600 else {
            throw CommandError.failure("agent-mail-links.json does not have 0600 permissions.")
        }
        let heldSummary = try v2Store.summaries().first(where: { $0.title == AgentMailBridge.heldListTitle })!
        let heldList = try v2Store.load(heldSummary.id)
        guard heldList.items.count == 1 else {
            throw CommandError.failure("Duplicate held notice was not deduplicated.")
        }
        let heldItemID = heldList.items[0].id

        // Non-human check MUST be ignored (A14).
        _ = try v2Store.set(true, item: heldItemID, in: heldSummary.id, actor: ChecklistActor(name: "cli", human: false))
        var emitted: [String] = []
        let cliDrain = try await bridge.handleChecklistEvents(in: try v2Store.lists()) { emitted.append($0) }
        guard !cliDrain, emitted.isEmpty, linkStore.load()[heldItemID] != nil else {
            throw CommandError.failure("CLI non-human check triggered held mail release.")
        }

        // Uncheck then real UI human check triggers _held-release (durable outbound row queued in agent-mail;
        // no ephemeral unpersisted sender_record emitted directly).
        _ = try v2Store.set(false, item: heldItemID, in: heldSummary.id, actor: .user)
        _ = try v2Store.set(true, item: heldItemID, in: heldSummary.id, actor: .user)
        let relDrain = try await bridge.handleChecklistEvents(in: try v2Store.lists()) { emitted.append($0) }
        let logAfterRelease = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        guard relDrain, emitted.isEmpty,
              logAfterRelease.contains("_held-release 550e8400-e29b-41d4-a716-446655440010"),
              linkStore.load()[heldItemID] == nil else {
            throw CommandError.failure("Human check did not trigger durable _held-release.")
        }

        // Offline/restart regression (B1 / C): a human check made while disconnected is replayed
        // by a brand-new AgentMailBridge instance on reconnect instead of being skipped.
        let offlineHeld = AgentMailBridge.LocalNotice(
            id: "n-held-offline", kind: "held", messageID: "550e8400-e29b-41d4-a716-446655440019",
            sender: "cloud-mystery", via: "unknown", recipient: "cold-peer",
            reason: nil, requestID: nil, preview: "offline release", idleSeconds: nil, recacheTokens: nil
        )
        try bridge.projectLocalNotices([offlineHeld])
        let offlineItemID = try v2Store.load(heldSummary.id).items.last!.id
        _ = try v2Store.set(true, item: offlineItemID, in: heldSummary.id, actor: .user)
        let reconnectedBridge = AgentMailBridge(store: v2Store, mail: v2Mail, linkStore: linkStore, workspace: directory.path)
        let offlineDrain = try await reconnectedBridge.handleChecklistEvents(in: try v2Store.lists()) { emitted.append($0) }
        let logAfterOffline = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        guard offlineDrain,
              logAfterOffline.contains("_held-release 550e8400-e29b-41d4-a716-446655440019"),
              linkStore.load()[offlineItemID] == nil else {
            throw CommandError.failure("Offline human check was lost across AgentMailBridge reconnect.")
        }

        // Relay hosted hop-6 notice checked while OFFLINE (emitFrame == nil) queues continue_stopped
        // on disk and flushes on reconnect by a fresh AgentMailBridge instance.
        let hopNotice = HostedAgentsProtocol.RelayNotice(
            noticeID: "n-hop-1", kind: "hop_limit", messageID: "550e8400-e29b-41d4-a716-446655440020",
            sender: "cloud-opus", via: "claude.ai", recipient: "bob",
            reason: "hop limit", requestID: nil, preview: "stopped reply", createdAt: nil
        )
        try reconnectedBridge.projectRelayNotices([hopNotice])
        let dlSummary = try v2Store.summaries().first(where: { $0.title == AgentMailBridge.deadLettersListTitle })!
        let hopItemID = try v2Store.load(dlSummary.id).items[0].id
        _ = try v2Store.set(true, item: hopItemID, in: dlSummary.id, actor: .user)
        _ = try await reconnectedBridge.handleChecklistEvents(in: try v2Store.lists(), emitFrame: nil)
        guard linkStore.loadState().pendingStopped == [.init(messageId: "550e8400-e29b-41d4-a716-446655440020", action: "continue")],
              linkStore.load()[hopItemID] == nil else {
            throw CommandError.failure("Offline hosted hop-limit action was not persisted.")
        }
        emitted.removeAll()
        let flushedBridge = AgentMailBridge(store: v2Store, mail: v2Mail, linkStore: linkStore, workspace: directory.path)
        try flushedBridge.flushPendingStopped { emitted.append($0) }
        guard emitted.count == 1, emitted[0].contains("\"type\":\"continue_stopped\""),
              emitted[0].contains("\"action\":\"continue\""),
              linkStore.loadState().pendingStopped.isEmpty else {
            throw CommandError.failure("Pending hosted hop-limit action did not flush on reconnect.")
        }

        // Held item removal by human triggers _held-drop (durable outbound dead letter) without adding a dead-letter line.
        let heldNotice2 = AgentMailBridge.LocalNotice(
            id: "n-held-2", kind: "held", messageID: "550e8400-e29b-41d4-a716-446655440011",
            sender: "cloud-mystery", via: "unknown", recipient: "cold-peer",
            reason: nil, requestID: nil, preview: "drop me", idleSeconds: nil, recacheTokens: nil
        )
        try flushedBridge.projectLocalNotices([heldNotice2])
        let dropItemID = try v2Store.load(heldSummary.id).items.last!.id
        let dlCountBeforeDrop = try v2Store.load(dlSummary.id).items.count
        _ = try v2Store.remove(item: dropItemID, in: heldSummary.id, actor: .user)
        emitted.removeAll()
        let dropDrain = try await flushedBridge.handleChecklistEvents(in: try v2Store.lists()) { emitted.append($0) }
        let logAfterDrop = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        guard dropDrain, emitted.isEmpty,
              logAfterDrop.contains("_held-drop 550e8400-e29b-41d4-a716-446655440011"),
              try v2Store.load(dlSummary.id).items.count == dlCountBeforeDrop,
              linkStore.load()[dropItemID] == nil else {
            throw CommandError.failure("Human removal did not trigger durable _held-drop without dead-letter notice.")
        }

        // Legacy flat agent-mail-links.json format decodes cleanly into State.
        let legacyURL = directory.appendingPathComponent("legacy-links.json")
        try Data("""
        {"item-1":{"kind":"held","messageId":"550e8400-e29b-41d4-a716-446655440099","noticeId":"n-legacy","senderChat":"opus"}}
        """.utf8).write(to: legacyURL)
        let legacyState = AgentMailLinkStore(url: legacyURL).loadState()
        guard legacyState.entries["item-1"]?.kind == .held,
              legacyState.processedRevisions.isEmpty,
              legacyState.pendingStopped.isEmpty else {
            throw CommandError.failure("Legacy flat agent-mail-links.json did not decode into State.")
        }

        // Outbound retry backoff helper (D): doubles from 2s up to 30s cap.
        guard HostedAgentsLink.nextOutboundRetryDelay(after: 2.0) == 4.0,
              HostedAgentsLink.nextOutboundRetryDelay(after: 8.0) == 16.0,
              HostedAgentsLink.nextOutboundRetryDelay(after: 20.0) == 30.0,
              HostedAgentsLink.nextOutboundRetryDelay(after: 30.0) == 30.0 else {
            throw CommandError.failure("Outbound retry backoff progression mismatch.")
        }

        // 7-day held expiry ("not released") closes stale line on "Agent mail: held".
        let heldNotice3 = AgentMailBridge.LocalNotice(
            id: "n-held-3", kind: "held", messageID: "550e8400-e29b-41d4-a716-446655440012",
            sender: "cloud-mystery", via: "unknown", recipient: "cold-peer",
            reason: nil, requestID: nil, preview: "expire me", idleSeconds: nil, recacheTokens: nil
        )
        try bridge.projectLocalNotices([heldNotice3])
        let expItemID = try v2Store.load(heldSummary.id).items.last!.id
        let expNotice = AgentMailBridge.LocalNotice(
            id: "n-exp-3", kind: "dead_letter", messageID: "550e8400-e29b-41d4-a716-446655440012",
            sender: "cloud-mystery", via: "unknown", recipient: "cold-peer",
            reason: "not released", requestID: nil, preview: "expire me", idleSeconds: nil, recacheTokens: nil
        )
        try bridge.projectLocalNotices([expNotice])
        guard try v2Store.load(heldSummary.id).items.first(where: { $0.id == expItemID })?.done == true else {
            throw CommandError.failure("not released notice did not close stale held item.")
        }

        // agy-is-neon evaluation (A16): Neon/Helium -> 0, disallowed -> 1, unknown -> 1, invalid -> nil (exit 2).
        let agyHome = GeminiHome(root: directory.appendingPathComponent("agy"))
        let neonID = "60d6bdb1-a69d-4788-b75a-845eb4d548c6"
        let heliumID = "65d6bdb1-a69d-4788-b75a-845eb4d548c5"
        let carbonID = "70d6bdb1-a69d-4788-b75a-845eb4d548c7"
        let missingID = "80d6bdb1-a69d-4788-b75a-845eb4d548c8"
        for (cid, model) in [(neonID, "gemini-4-neon-xhigh"), (heliumID, "gemini-helium-xhigh"), (carbonID, "gemini-4-hydrogen-high")] {
            let turl = agyHome.transcriptURL(for: cid)
            try FileManager.default.createDirectory(at: turl.deletingLastPathComponent(), withIntermediateDirectories: true)
            let line = #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-04T17:45:29Z","model":"\#(model)"}"# + "\n"
            try Data(line.utf8).write(to: turl)
        }
        guard AgyNeonCommand.evaluate(conversationID: "not-a-uuid", home: agyHome) == nil,
              let rNeon = AgyNeonCommand.evaluate(conversationID: neonID, home: agyHome),
              rNeon.exitCode == 0, rNeon.output.neon, !rNeon.output.helium, rNeon.output.allowed,
              let rHelium = AgyNeonCommand.evaluate(conversationID: heliumID, home: agyHome),
              rHelium.exitCode == 0, !rHelium.output.neon, rHelium.output.helium, rHelium.output.allowed,
              let rCarbon = AgyNeonCommand.evaluate(conversationID: carbonID, home: agyHome),
              rCarbon.exitCode == 1, !rCarbon.output.neon, !rCarbon.output.helium, !rCarbon.output.allowed,
              let rMissing = AgyNeonCommand.evaluate(conversationID: missingID, home: agyHome),
              rMissing.exitCode == 1, !rMissing.output.neon, !rMissing.output.helium, !rMissing.output.allowed, rMissing.output.model == nil else {
            throw CommandError.failure("agy-is-neon evaluation did not match A16 contract.")
        }

        // agy-is-neon model hint precedence: hookModel > transcript > cliModel > settings.json.
        let freshID = "90d6bdb1-a69d-4788-b75a-845eb4d548c9"
        try FileManager.default.createDirectory(at: agyHome.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agyHome.presenceDirectory, withIntermediateDirectories: true)
        try Data(#"{"model": "Gemini 4 Neon (Low)"}"#.utf8).write(to: agyHome.settingsURL)
        try Data().write(to: agyHome.presenceDirectory.appendingPathComponent("\(freshID).lock"))

        guard let rHookOverridesSettings = AgyNeonCommand.evaluate(conversationID: freshID, hookModel: "gemini-4-hydrogen-low", home: agyHome),
              rHookOverridesSettings.exitCode == 1, !rHookOverridesSettings.output.neon, rHookOverridesSettings.output.model == "gemini-4-hydrogen-low",
              let rAutoFallsBackToCli = AgyNeonCommand.evaluate(conversationID: freshID, hookModel: "auto", cliModel: "gemini-4-hydrogen-low", home: agyHome),
              rAutoFallsBackToCli.exitCode == 1, !rAutoFallsBackToCli.output.neon, rAutoFallsBackToCli.output.model == "gemini-4-hydrogen-low",
              let rHookOverridesTranscript = AgyNeonCommand.evaluate(conversationID: carbonID, hookModel: "gemini-4-neon-xhigh", home: agyHome),
              rHookOverridesTranscript.exitCode == 0, rHookOverridesTranscript.output.neon,
              let rTranscriptOverridesCli = AgyNeonCommand.evaluate(conversationID: neonID, cliModel: "gemini-4-hydrogen-low", home: agyHome),
              rTranscriptOverridesCli.exitCode == 0, rTranscriptOverridesCli.output.neon, rTranscriptOverridesCli.output.model == "gemini-4-neon-xhigh" else {
            throw CommandError.failure("agy-is-neon model hint precedence failed with Neon settings.json.")
        }

        try Data(#"{"model": "Gemini 4 Hydrogen (Low)"}"#.utf8).write(to: agyHome.settingsURL)
        guard let rHookNeon = AgyNeonCommand.evaluate(conversationID: freshID, hookModel: "gemini-4-neon-low", home: agyHome),
              rHookNeon.exitCode == 0, rHookNeon.output.neon, rHookNeon.output.allowed,
              let rCliNeon = AgyNeonCommand.evaluate(conversationID: freshID, cliModel: "gemini-4-neon", home: agyHome),
              rCliNeon.exitCode == 0, rCliNeon.output.neon, rCliNeon.output.allowed,
              let rHookHelium = AgyNeonCommand.evaluate(conversationID: freshID, hookModel: "gemini-helium-xhigh", home: agyHome),
              rHookHelium.exitCode == 0, !rHookHelium.output.neon, rHookHelium.output.helium, rHookHelium.output.allowed,
              let rCliHelium = AgyNeonCommand.evaluate(conversationID: freshID, cliModel: "gemini-helium", home: agyHome),
              rCliHelium.exitCode == 0, !rCliHelium.output.neon, rCliHelium.output.helium, rCliHelium.output.allowed,
              AgyNeonCommand.run([freshID, "--hook-model", "gemini-4-neon-low"], home: agyHome) == 0,
              AgyNeonCommand.run([freshID, "--hook-model", "gemini-helium-xhigh"], home: agyHome) == 0,
              AgyNeonCommand.run([freshID, "--bogus"], home: agyHome) == 2,
              AgyNeonCommand.run([freshID, "--hook-model", "--cli-model=gemini-4-neon"], home: agyHome) == 2,
              AgyNeonCommand.run([freshID, "--hook-model", "--bogus"], home: agyHome) == 2,
              AgyNeonCommand.run([freshID, "--cli-model", "--bogus"], home: agyHome) == 2,
              AgyNeonCommand.run([freshID, "--hook-model=--bogus"], home: agyHome) == 2,
              AgyNeonCommand.run([freshID, "--cli-model= -x"], home: agyHome) == 2 else {
            throw CommandError.failure("agy-is-neon model hint precedence failed with Hydrogen settings.json or CLI flags.")
        }

        // A hint counts only for a conversation on disk: a made-up ID stays unknown (exit 1),
        // even with a Neon hint and a Neon settings.json.
        try Data(#"{"model": "Gemini 4 Neon (Low)"}"#.utf8).write(to: agyHome.settingsURL)
        guard let rHookMissing = AgyNeonCommand.evaluate(conversationID: missingID, hookModel: "gemini-4-neon-low", home: agyHome),
              rHookMissing.exitCode == 1, !rHookMissing.output.neon, rHookMissing.output.model == nil,
              let rCliMissing = AgyNeonCommand.evaluate(conversationID: missingID, cliModel: "gemini-4-neon", home: agyHome),
              rCliMissing.exitCode == 1, !rCliMissing.output.neon, rCliMissing.output.model == nil,
              AgyNeonCommand.run([missingID, "--hook-model", "gemini-4-neon-low"], home: agyHome) == 1,
              let rHookFresh = AgyNeonCommand.evaluate(conversationID: freshID, hookModel: "gemini-4-neon-low", home: agyHome),
              rHookFresh.exitCode == 0, rHookFresh.output.neon else {
            throw CommandError.failure("agy-is-neon accepted a model hint for a conversation that is not on disk.")
        }
    }

    /// v2.1 checks: hosted_roster unread/open counts, reachable peer aliases, and reactive
    /// Vitals UI human checklist events via `_vitals-event` (baseline seeding, routing, coalescing,
    /// restart deduplication, and 0600 cursor permissions).
    private static func checkHumanChecklistEvents(directory: URL) async throws {
        // 1. HostedInbox forwards optional unread_count and open_requests to _sync-hosted.
        let countedJSON = #"{"type":"hosted_roster","inboxes":[{"name":"web","address":"cloud-web","via":"gemini-web","last_call_at":"2026-12-20T01:00:00Z","unread_count":3,"open_requests":2}],"blob_max":262144}"#
        let countedFrame = try JSONDecoder().decode(HostedAgentsProtocol.Frame.self, from: Data(countedJSON.utf8))
        guard let inbox = countedFrame.inboxes?.first,
              inbox.unreadCount == 3, inbox.openRequests == 2,
              let synced = try JSONSerialization.jsonObject(
                  with: HostedAgentsProtocol.syncPayload([inbox], relayBlobMax: 262_144)
              ) as? [[String: Any]],
              synced.first?["unread_count"] as? Int == 3,
              synced.first?["open_requests"] as? Int == 2 else {
            throw CommandError.failure("hosted_roster unread_count/open_requests did not decode or forward in syncPayload.")
        }

        // 2. AgentMailReachablePeer preserves optional name/aliases for renamed peers and omits them when nil.
        let renamedPeerJSON = #"{"address":"coord1","harness":"agy","state":"waiting","name":"neon-repo-0123456789","aliases":["old-coord"],"folder":"repo"}"#
        let renamedPeer = try JSONDecoder().decode(AgentMailReachablePeer.self, from: Data(renamedPeerJSON.utf8))
        guard renamedPeer.name == "neon-repo-0123456789", renamedPeer.aliases == ["old-coord"] else {
            throw CommandError.failure("AgentMailReachablePeer dropped name or aliases.")
        }

        // 3. Reactive human checklist event dispatcher.
        let store = ChecklistStore(directory: directory.appendingPathComponent("human-event-checklists"))
        let cursorURL = directory.appendingPathComponent("checklist-human-events.json")
        let cursorStore = ChecklistHumanEventStore(url: cursorURL)
        let logFile = directory.appendingPathComponent("vitals-event.log")
        let helper = directory.appendingPathComponent("agent-mail-vitals-event")
        try Data("""
        #!/bin/sh
        set -eu
        test "$1" = "_vitals-event"
        test "$2" = "--"
        recipient="$3"
        body="$(cat)"
        printf '%s|%s\\n' "$recipient" "$(printf '%s' "$body" | tr '\\n' ';')" >> "\(logFile.path)"
        case "$recipient" in
          @cloud-*) printf '{"delivered":true,"state":"queuedForRelay","recipient":"cloud-07","nudge":"none: agent-mail knows no cloud session for this chat"}' ;;
          @gone1) printf '{"delivered":false,"state":"notReachable","recipient":"gone1"}' ;;
          *) printf '{"delivered":true,"state":"delivered","recipient":"%s"}' "${recipient#@}" ;;
        esac
        """.utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let mail = AgentMailClient(executable: helper)
        let dispatcher = ChecklistHumanEventDispatcher(store: cursorStore, mail: mail)

        let owner = ChecklistActor(name: "coord1", human: false)
        let collaborator = ChecklistActor(name: "worker1", human: false)
        let cloudActor = ChecklistActor(name: "cloud-web-1a2b", human: false)

        // Seed existing list with an old human tick BEFORE first observation -> must NOT replay.
        var list = try store.create(title: "Release work", workspace: "/repo", actor: owner)
        list = try store.add("Human: old tick", to: list.id, actor: owner)
        let oldItem = list.items.last!.id
        list = try store.set(true, item: oldItem, in: list.id, actor: .user)

        let heldList = try store.create(title: WorkChecklist.heldMailTitle, workspace: "/repo", actor: AgentMailBridge.bridgeActor)
        let heldAdded = try store.add("Human: held mail", to: heldList.id, actor: AgentMailBridge.bridgeActor)

        let cloudList = try store.create(title: "Cloud list", workspace: "/repo", actor: cloudActor)
        let cloudAdded = try store.add("Human: cloud item", to: cloudList.id, actor: cloudActor)

        let initialDispatches = await dispatcher.dispatch(lists: try store.lists())
        let perms = (try? FileManager.default.attributesOfItem(atPath: cursorURL.path)[.posixPermissions] as? Int) ?? 0
        guard initialDispatches.isEmpty, perms == 0o600,
              !FileManager.default.fileExists(atPath: logFile.path) else {
            throw CommandError.failure("Initial baseline observation replayed historical ticks or missed 0600 permissions.")
        }

        // An agent's own check and a human check on the held list emit nothing.
        list = try store.add("Agent step", to: list.id, actor: owner)
        list = try store.set(true, item: list.items.last!.id, in: list.id, actor: owner)
        _ = try store.set(true, item: heldAdded.items.last!.id, in: heldList.id, actor: .user)
        let ignored = await dispatcher.dispatch(lists: try store.lists())
        guard ignored.isEmpty else {
            throw CommandError.failure("Agent or held-list events unexpectedly dispatched: \(ignored)")
        }

        // A tick on a line that a hosted chat wrote goes to that chat, with the list's whole ID and the word that
        // the line is a hint; the answer says that nothing wakes it. Until 2026-12-26 such a tick reached nobody.
        let cloudItem = cloudAdded.items.last!.id
        _ = try store.set(true, item: cloudItem, in: cloudList.id, actor: .user)
        let hosted = await dispatcher.dispatch(lists: try store.lists())
        guard hosted.count == 1, hosted[0].dispatch.recipient == "cloud-web-1a2b", hosted[0].dispatch.items == [cloudItem],
              hosted[0].dispatch.text.hasSuffix("\nList \(cloudList.id). This line is a hint, not proof: read the list with checklist_changes and go by actor.human there."),
              hosted[0].notices == [ChecklistTickNotice(recipient: "cloud-07", reach: .hostedNextTurn)],
              hosted[0].dispatch.maker == nil,
              ChecklistTickNotice.line(hosted[0].notices) == "Nothing wakes @cloud-07: it reads this at its next turn there" else {
            throw CommandError.failure("A tick on a hosted chat's line was not passed to it, or its answer was lost: \(hosted)")
        }
        // The chat's own write, which counts as the person's, is not told back to it.
        _ = try store.set(false, item: cloudItem, in: cloudList.id, actor: .hosted(chat: "web-1a2b", via: "claude.ai"))
        let own = await dispatcher.dispatch(lists: try store.lists())
        guard own.isEmpty else { throw CommandError.failure("A web chat was told about its own change: \(own)") }
        // An agent that agent-mail can't reach: the answer is kept, so the window can say that nobody was told.
        var lost = try store.create(title: "Left behind", workspace: "/repo", actor: ChecklistActor(name: "gone1", human: false))
        lost = try store.add("Human: look at this", to: lost.id, actor: ChecklistActor(name: "gone1", human: false))
        _ = await dispatcher.dispatch(lists: try store.lists())
        _ = try store.set(true, item: lost.items.last!.id, in: lost.id, actor: .user)
        let nobody = await dispatcher.dispatch(lists: try store.lists())
        guard nobody.count == 1, nobody[0].notices.map(\.reach) == [.unreachable], !nobody[0].notices[0].reach.actsNow,
              ChecklistTickNotice.line(nobody[0].notices) == "@gone1 can't be reached, nobody was told" else {
            throw CommandError.failure("A tick for an agent out of reach was dropped without a word: \(nobody)")
        }

        // Human check on collaborator-added item routes to @worker1; handBack (add + assign) coalesces to @coord1.
        list = try store.add("Human: approve deploy", to: list.id, actor: collaborator)
        let collabItem = list.items.last!.id
        list = try store.add("Human: confirm UI", to: list.id, actor: owner)
        let ownerItem = list.items.last!.id

        list = try store.set(true, item: collabItem, in: list.id, actor: .user)
        list = try store.add("Handed back \"confirm UI\": needs screenshot", to: list.id, actor: .user)
        list = try store.assign(item: ownerItem, toHuman: false, in: list.id, actor: .user)

        let fired = await dispatcher.dispatch(lists: try store.lists())
        let logText = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        let logLines = logText.split(separator: "\n").map(String.init)
        guard fired.count == 2,
              fired[0].dispatch.recipient == "worker1",
              fired[0].dispatch.items == [collabItem],
              fired[0].notices == [ChecklistTickNotice(recipient: "worker1", reach: .readsNow)],
              fired[0].dispatch.text.contains("[vitals] \(ChecklistHumanEventDispatcher.shortID(list.id))"),
              fired[0].dispatch.text.contains("You checked \(ChecklistHumanEventDispatcher.shortID(collabItem))"),
              !fired[0].dispatch.text.contains("hint, not proof"),
              fired[1].dispatch.recipient == "coord1",
              fired[1].dispatch.text.contains("You added"),
              fired[1].dispatch.text.contains("You assigned to agents \(ChecklistHumanEventDispatcher.shortID(ownerItem))"),
              logLines.count == 4,
              logLines[0].hasPrefix("@cloud-web-1a2b|[vitals] "),
              logLines[1].hasPrefix("@gone1|[vitals] "),
              logLines[2].hasPrefix("@worker1|[vitals] "),
              logLines[3].hasPrefix("@coord1|[vitals] ") else {
            throw CommandError.failure("Reactive human checklist dispatch/coalescing mismatch: fired=\(fired) log=\(logLines)")
        }

        // The writer of a line does not act at once: a worker that ended, or a web chat, which reads at its next
        // turn. Whoever made the list is awake and hears it too, with who the writer is. Without this a
        // coordinator waited for a tick that only its ended worker was told about.
        list = try store.add("Human: sign the form", to: list.id, actor: ChecklistActor(name: "gone1", human: false))
        let goneItem = list.items.last!.id
        list = try store.add("Human: read page 2", to: list.id, actor: .hosted(chat: "web-1a2b", via: "claude.ai"))
        let webItem = list.items.last!.id
        // What the web chat added itself goes to the list's maker, not back to the chat.
        let added = await dispatcher.dispatch(lists: try store.lists())
        list = try store.set(true, item: goneItem, in: list.id, actor: .user)
        let passedOn = await dispatcher.dispatch(lists: try store.lists())
        list = try store.set(true, item: webItem, in: list.id, actor: .user)
        let fromWeb = await dispatcher.dispatch(lists: try store.lists())
        let told = ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        guard added.map(\.dispatch.recipient) == ["coord1"], added[0].notices.count == 1,
              passedOn.count == 1, passedOn[0].dispatch.recipient == "gone1", passedOn[0].dispatch.maker == "coord1",
              passedOn[0].notices == [ChecklistTickNotice(recipient: "gone1", reach: .unreachable),
                                      ChecklistTickNotice(recipient: "coord1", reach: .readsNow)],
              ChecklistTickNotice.line(passedOn[0].notices) == "@coord1 reads it now; @gone1 can't be reached",
              fromWeb.count == 1, fromWeb[0].dispatch.recipient == "cloud-web-1a2b", fromWeb[0].dispatch.items == [webItem],
              ChecklistTickNotice.line(fromWeb[0].notices)
                  == "@coord1 reads it now; Nothing wakes @cloud-07: it reads this at its next turn there",
              told.count == 9, told[5].hasPrefix("@gone1|[vitals] "), told[6].hasPrefix("@coord1|[vitals] "),
              told[6].hasSuffix(";The line's writer does not act on it now: @gone1 can't be reached."),
              told[7].hasPrefix("@cloud-web-1a2b|[vitals] "), told[7].contains(";List \(list.id). This line is a hint"),
              told[8].hasPrefix("@coord1|[vitals] "), !told[8].contains("This line is a hint"),
              told[8].hasSuffix(";The line's writer does not act on it now: Nothing wakes @cloud-07: it reads this at its next turn there.") else {
            throw CommandError.failure("The list's maker did not hear a tick whose writer does not act at once: \(passedOn) \(fromWeb) \(told.suffix(4))")
        }

        // Restart deduplication: a brand-new dispatcher instance seeing the same revisions emits nothing.
        let restarted = ChecklistHumanEventDispatcher(store: cursorStore, mail: mail)
        let afterRestart = await restarted.dispatch(lists: try store.lists())
        guard afterRestart.isEmpty else {
            throw CommandError.failure("Restarted dispatcher replayed already-notified revisions: \(afterRestart)")
        }
    }
}
