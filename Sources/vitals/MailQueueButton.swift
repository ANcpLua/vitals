import Foundation
import VitalsCore
import VitalsKernel

/// The mail between agents as the menu sees it: what the **Messages** button counts. Its window is Pigeon's.
@MainActor
final class MailQueueFeature {
    private let url: URL
    private let isTestQueue: Bool
    private let hasWindow: @MainActor () -> Bool
    private let cleared: @MainActor () -> MailCleared?
    private var summary = MailQueueSummary.empty
    private var unavailable: String?
    private var broken: String?
    private var counting = false

    var onStatusChange: (@MainActor () -> Void)?
    /// How many mails wait for each chat, by inbox, for **Read** on its card.
    var onWaiting: (@MainActor ([String: Int]) -> Void)?

    /// - Parameter hasWindow: Whether Pigeon is there. Checks say so themselves.
    /// - Parameter cleared: When the window was cleared last. A test queue has a window of its own, which keeps that to itself.
    init(configuration: (url: URL, isTest: Bool) = MailQueueStore.configured(), hasWindow: @escaping @MainActor () -> Bool = { true },
         cleared: @escaping @MainActor () -> MailCleared? = { MailCleared.load() }) {
        self.hasWindow = hasWindow
        self.cleared = cleared
        url = configuration.url
        isTestQueue = configuration.isTest
    }

    var status: LauncherStatus {
        guard hasWindow() else { return LauncherStatus(.bad, "install Pigeon, which has the window") }
        return .mailQueue(summary, unavailable: unavailable, broken: broken, testQueue: isTestQueue)
    }

    /// Counts the queue for the button when the menu opens. It reads no mail text, keeps no
    /// connection, and nothing runs between two menus.
    func refresh() {
        guard !counting else { return }
        counting = true
        let url = url
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                MailQueueStore(url: url).read(includeText: false)
            }.value
            guard let self else { return }
            counting = false
            let before = (summary, unavailable, broken)
            switch result {
            case .success(let snapshot)?:
                let queue = MailQueue(rows: snapshot.rows, peers: snapshot.peers, truncated: snapshot.truncated)
                summary = queue.since(isTestQueue ? nil : cleared()).summary
                onWaiting?(queue.waitingCounts)
                (unavailable, broken) = (nil, nil)
            case .failure(.missing)?:
                (summary, unavailable, broken) = (.empty, MailQueueReadError.missing.message, nil)
            case .failure(let error)?:
                (summary, unavailable, broken) = (.empty, nil, error.message)
            case nil:
                return
            }
            if before != (summary, unavailable, broken) { onStatusChange?() }
        }
    }
}
