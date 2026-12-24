import VitalsCore

/// Runs an action when it is asked to, but keeps the runs apart as `ScanPace` says. What is asked
/// for in between is one more run at the end of the pause.
@MainActor
final class Paced {
    private let pause: () -> Duration
    private let action: () -> Void
    private var waiting: Task<Void, Never>?
    private var due: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?

    init(pause: @escaping () -> Duration, action: @escaping () -> Void) {
        self.pause = pause
        self.action = action
    }

    /// A run that already waits comes earlier when this change may not wait that long.
    func request(for change: RosterChange = .turns) {
        guard change != .none else { return }
        let delay = ScanPace.delay(pause: ScanPace.pause(pause(), for: change), sinceLast: last.map { $0.duration(to: .now) })
        let wanted = ContinuousClock.now + delay
        if let waiting {
            guard let due, wanted < due else { return }
            waiting.cancel()
        }
        due = wanted
        waiting = Task { [weak self] in
            do { try await Task.sleep(for: delay, tolerance: delay / 10) } catch { return }
            guard let self, !Task.isCancelled else { return }
            waiting = nil
            last = .now
            action()
        }
    }

    /// Drops what waits; the next request does not wait for the pause either.
    func reset() {
        waiting?.cancel()
        waiting = nil
        last = nil
    }
}
