import Foundation
import VitalsCore
import VitalsKernel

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
              HostedAgentsConfiguration.load(endpoint: nil, registry: registry) == nil,
              HostedAgentsConfiguration.load(endpoint: "ws://example.com/link", registry: registry) == nil else {
            throw CommandError.failure("The hosted link misread its registry or allowed a cleartext remote URL.")
        }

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
            .cloud(.send(to: "-fixture", text: "--flag-shaped message", requestReply: true), chat: "test", timeout: 5)
        guard let json = try JSONSerialization.jsonObject(with: receipt) as? [String: Any],
              json["wakesIdleChat"] as? String == "fixture" else {
            throw CommandError.failure("Cloud mail did not preserve the agent-mail receipt.")
        }
    }
}
