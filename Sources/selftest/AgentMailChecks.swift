import Foundation
import VitalsCore
import VitalsKernel

private struct MailCheckFailure: Error {
    let detail: String
    init(_ detail: String) { self.detail = detail }
}

func runAgentMailChecks() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("vitals-mail-\(UUID().uuidString)")
    try manager.createDirectory(at: root, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let helper = root.appendingPathComponent("test agent-mail")
    let fixture = #"""
    #!/usr/bin/python3
    import json, sys
    args = sys.argv[1:]
    body = sys.stdin.buffer.read().decode("utf-8")
    if args == ["list", "--json"] and not body:
        sys.stderr.write("fixture diagnostic\n" * 8000)
        result = [{"name":"fixture-one","label":"Build review","harness":"other",
                   "session":"sample-session","live":True,"cwd":"/tmp/" + "a"*100000}]
    elif args == ["list", "--json", "--snapshot", "--reachable"] and not body:
        result = [{"address":"fixture-one","harness":"claude","state":"working","folder":"repo","title":"Build review"},
                  {"address":"human","harness":"human","state":"working"}]
    elif args == ["--human","read"] and not body:
        result = [{"from":"fixture-one","text":"plain"},
                  {"from":"fixture-two","text":"question","reply_id":"sample-id"}]
    elif args == ["--human","send","--request-reply","--","@fixture-one"]:
        assert body == "-option 📡\n'quote' $(fixture)\n"
        result = {"acceptedByLocalInbox":["fixture-one"]}
    elif args == ["--human","all","--request-reply"] and body == "status":
        result = {"acceptedByLocalInbox":["fixture-one","fixture-two"]}
    elif args == ["--human","reply","--","sample-id"] and body == "answer":
        result = {"acceptedByLocalInbox":["fixture-two"],"inReplyTo":"sample-id"}
    elif args == ["--human","send","--","@gone"]:
        sys.stderr.write("agent-mail: no unique live recipient\n")
        sys.exit(1)
    elif args == ["--human","all"] and body == "malformed":
        print("{}")
        sys.exit(0)
    else:
        sys.stderr.write("Unexpected fixture arguments or input")
        sys.exit(2)
    print(json.dumps(result))
    """#
    try Data(fixture.utf8).write(to: helper)
    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let client = AgentMailClient(executable: helper)
    let roster = try await client.roster()
    guard roster.count == 1, roster[0].id == "fixture-one", roster[0].label == "Build review",
          roster[0].harness == "other", roster[0].session == "sample-session", roster[0].live,
          roster[0].cwd.count == 100005 else { throw MailCheckFailure("roster") }
    // A roster from before agent-mail named sessions has no address; a newer one does.
    let named = try JSONDecoder().decode([AgentMailPeer].self, from: Data(#"""
    [{"name":"claude-example-0123456789","address":"onboarding","ref":"00cf40","aliases":["consoleapp1-56"],
      "label":"onboarding","harness":"claude","session":"sample","live":true,"cwd":"/tmp"},
     {"name":"cloud-gemini-skillcheck-4m9x","address":"cloud-gemini-skillcheck-4m9x","ref":"92ae49","aliases":[],
      "label":"gemini-skillcheck-4m9x","harness":"cloud","session":"gemini-skillcheck-4m9x","live":false,"cwd":"",
      "via":"gemini-web","lastCallAt":"2026-12-07T21:29:42Z"}]
    """#.utf8))
    let expectedLastCall = GeminiSessionParser.parseTimestamp("2026-12-07T21:29:42Z")
    guard roster[0].address.isEmpty, roster[0].aliases.isEmpty, roster[0].messagingName == "fixture-one",
          roster[0].harnessKind == .other("other"), roster[0].harnessKind.rawValue == "other",
          !roster[0].hasRedundantCloudLabel,
          roster[0].via == nil, roster[0].lastCallAt == nil,
          named.count == 2,
          let peer = named.first, peer.harnessKind == .claude, peer.messagingName == "onboarding", peer.ref == "00cf40",
          ["@onboarding", "Onboarding", "consoleapp1-56", "@claude-example-0123456789", "onboarding [00cf40]"]
            .allSatisfy(peer.answers(to:)),
          !peer.answers(to: "onboarding [ffffff]"), !peer.answers(to: "other"),
          try JSONDecoder().decode(AgentMailPeer.self, from: JSONEncoder().encode(peer)) == peer,
          let cloudPeer = named.last, cloudPeer.harnessKind == .cloud, cloudPeer.hasRedundantCloudLabel,
          AgentHarness(rawValue: "agy") == .agy, AgentHarness(rawValue: "app") == .app,
          cloudPeer.via == "gemini-web", cloudPeer.lastCallAt == expectedLastCall,
          try JSONDecoder().decode(AgentMailPeer.self, from: JSONEncoder().encode(cloudPeer)) == cloudPeer else {
        throw MailCheckFailure("session names")
    }
    let reachable = try await client.reachableRoster()
    guard reachable == [AgentMailReachablePeer(address: "fixture-one", harness: "claude", state: "working",
                                               folder: "repo", title: "Build review"),
                        AgentMailReachablePeer(address: "human", harness: "human", state: "working")],
          let shortForm = String(data: try JSONEncoder().encode(reachable[1]), encoding: .utf8),
          !shortForm.contains("folder"), !shortForm.contains("title") else {
        throw MailCheckFailure("reachable roster")
    }
    let messages = try await client.read()
    guard messages == [AgentMailMessage(from: "fixture-one", text: "plain"),
                       AgentMailMessage(from: "fixture-two", text: "question", replyID: "sample-id")] else {
        throw MailCheckFailure("inbox")
    }
    let sent = try await client.send(to: "fixture-one", text: "-option 📡\n'quote' $(fixture)\n", requestReply: true)
    let all = try await client.broadcast(text: "status", requestReply: true)
    let reply = try await client.reply(to: "sample-id", text: "answer")
    guard sent.acceptedByLocalInbox == ["fixture-one"], sent.inReplyTo == nil,
          all.acceptedByLocalInbox == ["fixture-one", "fixture-two"],
          reply.acceptedByLocalInbox == ["fixture-two"], reply.inReplyTo == "sample-id" else {
        throw MailCheckFailure("delivery receipts")
    }
    do {
        _ = try await client.send(to: "@gone", text: "hello")
        throw MailCheckFailure("expected a failed send")
    } catch AgentMailError.failed(let detail) where detail == "agent-mail: no unique live recipient" {}
    do {
        _ = try await client.broadcast(text: "malformed")
        throw MailCheckFailure("expected an invalid receipt")
    } catch AgentMailError.invalidResponse {}
    do {
        _ = try await client.send(to: "fixture-one", text: String(repeating: "📡", count: 4001))
        throw MailCheckFailure("expected UTF-8 byte limit")
    } catch AgentMailError.invalidMessage {}
    print("ok    agent-mail roster, human delivery, tracked replies and error feedback")
}
