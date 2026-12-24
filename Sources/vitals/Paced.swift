import VitalsCore

/// Runs an action when it is asked to, but keeps the runs apart as `ScanPace` says. What is asked
/// for in between is one more run at the end of the pause.
@MainActor
final class Paced {
    private let pause: () -> Duration
    private let action: () -> Void
    private var waiting: Task<Void, Never>?
    private var last: ContinuousClock.Instant?

    init(pause: @escaping () -> Duration, action: @escaping () -> Void) {
        self.pause = pause
        self.action = action
    }

    func request() {
        guard waiting == nil else { return }
        let delay = ScanPace.delay(pause: pause(), sinceLast: last.map { $0.duration(to: .now) })
        waiting = Task { [weak self] in
            do { try await Task.sleep(for: delay, tolerance: delay / 10) } catch { return }
            guard let self else { return }
            waiting = nil
            last = .now
            action()
        }
    }

    /// The action was just run some other way; the pause counts from here.
    func ran() {
        waiting?.cancel()
        waiting = nil
        last = .now
    }

    /// Drops what waits; the next request does not wait for the pause either.
    func reset() {
        waiting?.cancel()
        waiting = nil
        last = nil
    }
}
