import Foundation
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
        try await checkWait(directory: directory, store: store, id: id)
    }

    private final class LinkFixture: HostedAgentsLinkControl {
        var onStatus: ((Date?) -> Void)?
        private(set) var stopped = false
        func start(onStatus: @escaping (Date?) -> Void) { self.onStatus = onStatus }
        func stop() { stopped = true }
    }

    private static func checkSwitch(configuration: HostedAgentsConfiguration?) throws {
        let suite = "vitals-hosted-agents-fixture-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite), let configuration else {
            throw CommandError.failure("Could not make hosted agents switch fixtures.")
        }
        defer { defaults.removePersistentDomain(forName: suite) }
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
}
