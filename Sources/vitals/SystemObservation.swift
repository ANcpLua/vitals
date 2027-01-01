import Darwin
import VitalsCore
import VitalsKernel

enum SystemObservation {
    /// CPU rates need a previous frame. One-shot callers and the first menu sample
    /// take a short initial interval, then the running app reuses its last frame. macOS answers with the same CPU
    /// counters for up to a second when it is asked often, so less than that read as no load at all now and then.
    static func capture(
        previous: Frame? = nil,
        refreshPurgeableDisk: Bool = true,
        includeProcessFootprint: Bool = true
    ) -> Result<(frame: Frame, snapshot: Snapshot), MetricsError> {
        let baseline: Result<Frame, MetricsError>
        if let previous {
            baseline = .success(previous)
        } else {
            baseline = Sampler.capture(
                refreshPurgeableDisk: refreshPurgeableDisk,
                includeProcessFootprint: includeProcessFootprint
            ).map { first in
                usleep(1_000_000)
                return first
            }
        }
        return baseline.flatMap { before in
            Sampler.capture(
                refreshPurgeableDisk: refreshPurgeableDisk,
                includeProcessFootprint: includeProcessFootprint
            ).map { current in
                (current, Derive.snapshot(previous: before, current: current))
            }
        }
    }
}
