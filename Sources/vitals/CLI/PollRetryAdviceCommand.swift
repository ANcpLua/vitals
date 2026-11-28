import Foundation

/// The menu owns the live ballot. A CLI retry goes through that process so it
/// observes the same eligibility checks and cannot overwrite a concurrent vote.
@MainActor
enum PollRetryAdviceCommand {
    static let request = Notification.Name("dev.ancplua.vitals.retryPollAdvice")
    static let receipt = Notification.Name("dev.ancplua.vitals.pollAdviceRetryReceipt")

    private final class Receipt: NSObject {
        var accepted: Bool?
        @objc func receive(_ note: Notification) { accepted = note.userInfo?["accepted"] as? Bool }
    }

    static func run(_ arguments: [String]) throws {
        guard arguments.count == 1, let id = arguments.first, !id.isEmpty, id.utf8.count <= 256 else {
            throw CommandError.usage("poll-retry-advice REQUEST_ID")
        }
        let center = DistributedNotificationCenter.default()
        let token = UUID().uuidString
        let receiver = Receipt()
        center.addObserver(receiver, selector: #selector(Receipt.receive(_:)), name: receipt, object: token)
        defer { center.removeObserver(receiver) }
        center.postNotificationName(request, object: token, userInfo: ["requestID": id], deliverImmediately: true)
        let deadline = Date().addingTimeInterval(10)
        while receiver.accepted == nil && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.1)))
        }
        guard let accepted = receiver.accepted else {
            throw CommandError.failure("Could not confirm the retry with the Vitals menu. Check poll-status for the current state.")
        }
        guard accepted else { throw CommandError.failure("No eligible failed handoff for that request ID.") }
        Printer.out("Vitals accepted the adviser retry.")
    }
}
