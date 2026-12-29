import Foundation
import VitalsCore
import VitalsKernel

/// What the **Messages** button counts, on an invented queue.
@MainActor
enum MailQueueButtonChecks {
    static func run() throws {
        func wait(_ what: String, until done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(6)
            while !done(), Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03)) }
            if !done() { throw CommandError.failure("The mail queue check timed out: \(what).") }
        }
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-mail-button-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try MailQueueFixture.write(to: root)
        @MainActor final class Record { var redraws = 0 }
        let record = Record()
        // The Messages button says nothing before the menu asks, then counts what no chat has read.
        let feature = MailQueueFeature(configuration: (url, true))
        feature.onStatusChange = { record.redraws += 1 }
        guard feature.status.badge == nil, feature.status.text == "no mail on its way · test queue" else {
            throw CommandError.failure("The mail queue button counted before the menu asked, or lost its name or icon.")
        }
        feature.refresh()
        try wait("the button's count") { record.redraws == 1 }
        guard feature.status.tone == .neutral, feature.status.badge == "8",
              feature.status.text == "8 not read · 1 not answered · 2 held for you · test queue" else {
            throw CommandError.failure("The mail queue button does not count the invented queue: \(feature.status).")
        }
        feature.refresh()
        settle(0.4)
        guard record.redraws == 1 else {
            throw CommandError.failure("An unchanged mail count redrew the launcher.")
        }
        // **Clear all** in Pigeon's window takes its number with it, and **Show them** brings it back.
        guard case .success(let read)? = MailQueueStore(url: url).read(includeText: false) else {
            throw CommandError.failure("The invented mail store cannot be read.")
        }
        var cleared: MailCleared? = MailCleared(of: MailQueue(rows: read.rows, peers: read.peers))
        let beside = MailQueueFeature(configuration: (url, false), cleared: { cleared })
        beside.onStatusChange = { record.redraws += 1 }
        beside.refresh()
        settle(0.4)
        guard beside.status.badge == nil, beside.status.text == "no mail on its way" else {
            throw CommandError.failure("After Clear all the button still counts: \(beside.status).")
        }
        cleared = nil
        beside.refresh()
        try wait("the count of the mail that is shown again") { beside.status.badge == "8" }
        let absent = MailQueueFeature(configuration: (root.appendingPathComponent("absent/mail.sqlite"), false))
        absent.refresh()
        try wait("the count of a missing store") { absent.status.tone == .off }
        guard absent.status.text == "agent-mail has no mail store yet" else {
            throw CommandError.failure("A Mac without agent-mail's store does not show the mail queue button as off.")
        }
    }
}
