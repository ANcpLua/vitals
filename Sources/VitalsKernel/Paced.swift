import VitalsCore

/// Runs an action when it is asked to, but keeps the runs apart as `ScanPace` says. What is asked
/// for in between is one more run at the end of the pause.
@MainActor
public final class Paced {
    private let pause: () -> Duration
    private let action: () -> Void
    private var waiting: Task<Void, Never>?
    private var last: ContinuousClock.Instant?

    public init(pause: @escaping () -> Duration, action: @escaping () -> Void) {
        self.pause = pause
        self.action = action
    }

    public func request() {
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

    /// Drops what waits; the next request does not wait for the pause either.
    public func reset() {
        waiting?.cancel()
        waiting = nil
        last = nil
    }
}
