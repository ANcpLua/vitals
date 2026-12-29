import Darwin
import Foundation
import VitalsCore
import VitalsKernel

/// The state that Pigeon writes and Vitals shows: it holds while the program runs, and its end is heard.
@MainActor
func runMailLinkChecks() async {
    func expect(_ condition: Bool, _ message: String) { if !condition { fail("mail link: \(message)") } }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-link-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = MailLinkFolder(url: root)
    do {
        expect(folder.state() == nil && !folder.isOn && folder.state().label == "Not running"
               && folder.state().relayLink == .notRunning, "an empty folder holds a link")
        try folder.set(on: true)
        expect(folder.isOn, "the switch does not turn on")
        try folder.set(on: false)
        try folder.set(on: false)
        expect(!folder.isOn, "the switch does not turn off")

        // A `sleep` stands for the program: the watch hears of its end, and the state is gone with the lock.
        let program = Process()
        program.executableURL = URL(fileURLWithPath: "/bin/sleep")
        program.arguments = ["30"]
        try program.run()
        let held = try folder.hold()
        expect(held != nil, "the place of the link was not free")
        let second = try folder.hold()
        expect(second == nil, "a second link got the place of the first")
        try folder.save(MailLinkState(phase: .connecting, pid: program.processIdentifier))
        var seen: [String] = []
        var watch: MailLinkWatch?
        watch = MailLinkWatch(folder) { seen.append((watch?.state).label) }
        expect((watch?.state).label == "Connecting", "the watch does not start with the state")
        func wait(_ what: String, _ condition: () -> Bool) async {
            let end = Date(timeIntervalSinceNow: 5)
            while !condition(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
            expect(condition(), what)
        }
        let since = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 7, minute: 5))!
        try folder.save(MailLinkState(phase: .connected, since: since, takesRetract: true, pid: program.processIdentifier))
        await wait("a new state is not seen") { seen.last == "Connected since 07:05" && watch?.state?.takesRetract == true }
        try held?.close()
        program.terminate()
        await wait("the end of the program is not seen") { seen.last == "Not running" && watch?.state == nil }
        expect(MailLinkState(phase: .off, pid: 1) == MailLinkState(phase: .off, pid: 1)
               && Optional(MailLinkState(phase: .notSetUp)).label == "Not set up", "the words of the states")

        // A registry that cannot be read is no word about the link.
        let registry = root.appendingPathComponent("keys.json")
        expect(HostedAgentsConfiguration.setup(endpoint: nil, registry: registry) == .missing, "no registry is not a missing setup")
        try Data(#"{"keys":[{"name":"half"#.utf8).write(to: registry)
        expect(HostedAgentsConfiguration.setup(endpoint: nil, registry: registry) == .unreadable, "a broken registry counts as a missing setup")

        // Two programs change the file of mail that is taken back: neither loses what the other wrote.
        let store = MailRetractionStore(url: root.appendingPathComponent("mail-retractions.json"))
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            try? store.update { $0.append(MailRetraction(key: "k\(index)", chat: "c", recipient: "@cloud-07", askedAt: since)) }
        }
        expect(store.load().count == 40, "changes at the same time were lost: \(store.load().count) of 40")
        try store.update { $0[0].answer = .init(status: .read, at: since) }
        expect(store.load()[0].answer?.outcome == .readAtRelay && !store.load()[0].isOpen && store.load()[1].isOpen,
               "an answer does not come back as written")
    } catch {
        fail("mail link: \(error)")
    }
    print("ok    mail link: one at a time, its state and its end are seen, a broken registry says nothing, no change is lost")
}
