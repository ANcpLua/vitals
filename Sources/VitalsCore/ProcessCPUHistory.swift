/// Fixed-length CPU history per process identity. One slot per sample, so
/// `capacity` samples at the menu's 2 s tick cover the last 60 s. Unlike the
/// EMA smoother this keeps raw values: a process that spikes to 300% for one
/// sample every 20 s stays visible as a spike for a full window.
///
/// A process that disappears keeps its ring for `grace` further samples
/// (appended as `nil`) so the row can linger dimmed before it drops out.
public struct ProcessCPUHistory: Sendable {
    public struct Identity: Hashable, Sendable {
        public let pid: Int32
        public let ppid: Int32
        public let name: String

        public init(_ process: ProcessView) {
            pid = process.pid
            ppid = process.ppid
            name = process.name
        }
    }

    /// One process's window. `samples` is oldest first, always `capacity`
    /// long; `nil` means no reading (before first sight, or after exit).
    public struct Track: Sendable, Equatable {
        public let last: ProcessView
        public let samples: [Double?]
        public let isAlive: Bool
        public let peak: Double
        public let total: Double
    }

    private struct Ring: Sendable {
        // NaN represents a missing reading (nil), halving slot storage vs [Double?].
        var slots: [Double]
        var next = 0
        var missing = 0
        var lastSeen: UInt64
        var last: ProcessView

        init(capacity: Int, last: ProcessView, generation: UInt64) {
            slots = Array(repeating: .nan, count: capacity)
            self.lastSeen = generation
            self.last = last
        }

        mutating func push(_ value: Double?) {
            slots[next] = value ?? .nan
            next += 1
            if next == slots.count { next = 0 }
        }

        mutating func record(_ value: Double?, last: ProcessView, generation: UInt64) {
            push(value)
            missing = 0
            lastSeen = generation
            self.last = last
        }

        mutating func recordMissing(grace: Int) -> Bool {
            missing += 1
            if missing > grace { return true }
            push(nil)
            return false
        }

        var ordered: [Double?] {
            var result: [Double?] = []
            result.reserveCapacity(slots.count)
            for i in next..<slots.count {
                let value = slots[i]
                result.append(value.isNaN ? nil : value)
            }
            for i in 0..<next {
                let value = slots[i]
                result.append(value.isNaN ? nil : value)
            }
            return result
        }
    }

    public let capacity: Int
    public let grace: Int
    private var rings: [Identity: Ring] = [:]
    private var generation: UInt64 = 0

    public init(capacity: Int = 30, grace: Int = 5) {
        precondition(capacity > 0)
        self.capacity = capacity
        self.grace = max(0, grace)
    }

    /// Records one sample for every live process and a `nil` for every
    /// identity that vanished. Identities missing for more than `grace`
    /// samples are dropped.
    public mutating func record(_ processes: [ProcessView]) {
        generation &+= 1
        let current = generation
        for process in processes {
            let identity = Identity(process)
            if rings[identity]?.record(process.cpuPercent, last: process, generation: current) == nil {
                var ring = Ring(capacity: capacity, last: process, generation: current)
                ring.push(process.cpuPercent)
                rings[identity] = ring
            }
        }
        var vanished: [Identity] = []
        for (identity, ring) in rings where ring.lastSeen != current {
            vanished.append(identity)
        }
        for identity in vanished {
            if rings[identity]?.recordMissing(grace: grace) == true {
                rings.removeValue(forKey: identity)
            }
        }
    }

    /// Whether the window still holds samples of this identity.
    public func contains(_ identity: Identity) -> Bool { rings[identity] != nil }

    public func track(_ identity: Identity) -> Track? {
        rings[identity].map(Self.track)
    }

    /// Every tracked identity, ranked by window peak, then window total,
    /// then footprint. Ranking by the window rather than the latest sample
    /// keeps the list from reshuffling on every tick.
    public func tracks() -> [Track] {
        rings.values.map(Self.track).sorted(by: Self.ranked)
    }

    /// Element-wise sum of several identities' windows, for process groups.
    /// A slot is `nil` only when no member has a reading there.
    public func series(_ identities: [Identity]) -> [Double?] {
        var sum = [Double?](repeating: nil, count: capacity)
        for identity in identities {
            guard let ring = rings[identity] else { continue }
            let count = ring.slots.count
            var out = 0
            for i in ring.next..<count {
                let value = ring.slots[i]
                if !value.isNaN { sum[out] = (sum[out] ?? 0) + value }
                out += 1
            }
            for i in 0..<ring.next {
                let value = ring.slots[i]
                if !value.isNaN { sum[out] = (sum[out] ?? 0) + value }
                out += 1
            }
        }
        return sum
    }

    public func peak(_ identities: [Identity]) -> Double {
        series(identities).compactMap { $0 }.max() ?? 0
    }

    public static func ranked(_ lhs: Track, _ rhs: Track) -> Bool {
        guard lhs.peak == rhs.peak else { return lhs.peak > rhs.peak }
        guard lhs.total == rhs.total else { return lhs.total > rhs.total }
        return (lhs.last.footprintBytes ?? 0) > (rhs.last.footprintBytes ?? 0)
    }

    private static func track(_ ring: Ring) -> Track {
        let samples = ring.ordered
        let values = samples.compactMap { $0 }
        return Track(
            last: ring.last,
            samples: samples,
            isAlive: ring.missing == 0,
            peak: values.max() ?? 0,
            total: values.reduce(0, +)
        )
    }
}
