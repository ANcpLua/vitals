import Foundation

/// A test run that is going on: the topmost process that is a test command, with everything it started.
public struct TestRun: Equatable, Sendable {
    public let pid: Int32
    /// Fixed words such as "dotnet test". Never what else stood in the command, which can be private.
    public let command: String
    /// Of one core, like every process in Vitals.
    public let cpuPercent: Double
    public let seconds: Double

    public init(pid: Int32, command: String, cpuPercent: Double, seconds: Double) {
        self.pid = pid
        self.command = command
        self.cpuPercent = cpuPercent
        self.seconds = seconds
    }
}

/// Which test commands run and how much of the Mac they take.
public enum TestLoad {
    /// Only what costs most is looked at. A test run that is not among it is not the reason for anything.
    static let looked = 10

    /// - Parameters:
    ///   - arguments: The command line of a process, nil when it cannot be read. Asked for the costliest and their parents.
    ///   - age: Seconds since a process started.
    public static func runs(_ processes: [ProcessView], arguments: (Int32) -> [String]?, age: (Int32) -> Double?) -> [TestRun] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first }
        func ancestry(_ pid: Int32) -> [Int32] { self.ancestry(pid, byPID) }
        var commands: [Int32: String?] = [:]
        func command(_ pid: Int32) -> String? {
            if let known = commands[pid] { return known }
            let found = arguments(pid).flatMap(self.command(of:))
            commands[pid] = .some(found)
            return found
        }
        let costliest = processes.filter { ($0.cpuPercent ?? 0) >= 1 }.sorted { $0.cpuPercent ?? 0 > $1.cpuPercent ?? 0 }.prefix(looked)
        // `./pack.sh check` starts a selftest: the topmost one is the run.
        let roots = Set(costliest.compactMap { process in ancestry(process.pid).last { command($0) != nil } })
        guard !roots.isEmpty else { return [] }
        var cost: [Int32: Double] = [:]
        for process in processes {
            guard let used = process.cpuPercent, let root = ancestry(process.pid).last(where: roots.contains) else { continue }
            cost[root, default: 0] += used
        }
        return roots.map { TestRun(pid: $0, command: command($0) ?? "", cpuPercent: cost[$0] ?? 0, seconds: age($0) ?? 0) }
            .sorted { ($1.cpuPercent, $0.pid) < ($0.cpuPercent, $1.pid) }
    }

    static func ancestry(of pid: Int32, in processes: [ProcessView]) -> [Int32] {
        ancestry(pid, Dictionary(processes.map { ($0.pid, $0) }) { first, _ in first })
    }

    private static func ancestry(_ pid: Int32, _ byPID: [Int32: ProcessView]) -> [Int32] {
        var chain: [Int32] = [], next = pid
        while next > 1, let process = byPID[next], !chain.contains(next) {
            chain.append(next)
            next = process.ppid
        }
        return chain
    }

    /// The test command in a command line, nil for everything else. A build alone is none. What stands inside the text of
    /// `zsh -c` is not read, because the program it starts is seen by itself.
    public static func command(of arguments: [String]) -> String? {
        var words = arguments[...]
        func base(_ word: String?) -> String { word.map { String($0.split(separator: "/").last ?? "") } ?? "" }
        // An interpreter or `heavy` in front of the real command.
        while let first = words.first {
            let name = base(first).lowercased()
            let holds = ["bash", "sh", "zsh", "env", "heavy", "node", "caffeinate", "time", "nice"].contains(name) || name.hasPrefix("python")
            guard holds, words.count > 1 else { break }
            if name.hasPrefix("python"), words.dropFirst().first == "-m" {
                return ["pytest", "unittest"].contains(words.dropFirst(2).first) ? words.dropFirst(2).first : nil
            }
            guard words.dropFirst().first?.hasPrefix("-") == false else { return nil }
            words = words.dropFirst()
        }
        let program = base(words.first), rest = words.dropFirst().filter { !$0.hasPrefix("-") }
        let first = rest.first ?? ""
        switch program {
        case "dotnet":
            if first == "test" { return "dotnet test" }
            return base(rest.first { $0.hasSuffix(".dll") }).lowercased().hasPrefix("testhost") ? "dotnet test" : nil
        case "swift", "bun", "cargo", "go", "npm", "pnpm", "yarn", "deno", "playwright":
            if first == "test" { return "\(program) test" }
            return first == "run" && rest.dropFirst().first == "test" ? "\(program) run test" : nil
        case "swift-test", "xctest": return "swift test"
        case "pack.sh": return first == "check" ? "./pack.sh check" : nil
        case "pytest", "jest", "vitest", "selftest": return program
        case "testhost", "testhost.exe", "vstest.console": return "dotnet test"
        case "vitals": return first.hasSuffix("-selftest") ? "selftest" : nil
        default:
            if program.hasSuffix("-selftest") { return "selftest" }
            // A test project on Microsoft.Testing.Platform is a program of its own. Its name is the project's.
            return program.hasSuffix(".Tests") || program.hasSuffix("Tests") ? "test program" : nil
        }
    }
}

/// What the scolding canary says, in the window, for VoiceOver and in the shell.
public struct CanaryWarning: Equatable, Sendable {
    public struct Bar: Equatable, Sendable {
        public let command: String
        /// Of the whole Mac.
        public let percent: Int

        public init(command: String, percent: Int) {
            self.command = command
            self.percent = percent
        }
    }

    public static let headline = "All the tests again?!"
    public static let question = "Do you need all of them right now? CI can run them too."
    /// More than these do not fit beside the bird.
    static let most = 3

    public let percent: Int
    public let bars: [Bar]

    public init(load: Double, cores: Int, runs: [TestRun]) {
        percent = Int((load * 100).rounded())
        bars = runs.prefix(Self.most).map { Bar(command: $0.command, percent: Int(($0.cpuPercent / Double(max(1, cores))).rounded())) }
    }

    public var loadText: String { "The Mac is \(percent) % busy." }
    public var spoken: String {
        ([Self.headline, loadText] + bars.map { "\($0.command) uses \($0.percent) %." } + [Self.question]).joined(separator: " ")
    }

    public static let example = CanaryWarning(load: 0.82, cores: 10, runs: [
        TestRun(pid: 2, command: "dotnet test", cpuPercent: 480, seconds: 90), TestRun(pid: 3, command: "bun test", cpuPercent: 190, seconds: 50)
    ])
}

/// What the agent whose tests they are can read, which interoception tells it (`canary` in the dotfiles). Whose they are it
/// finds among the parents, so nobody else has to hear of it.
public struct CanaryCall: Codable, Equatable, Sendable {
    public struct Run: Codable, Equatable, Sendable {
        public let command: String
        /// Of the whole Mac.
        public let percent: Int
        /// The run and every process above it, the nearest first.
        public let pids: [Int32]
    }

    /// In milliseconds since 1970.
    public let at: Int
    public let percent: Int
    public let runs: [Run]

    public init(at: Date, load: Double, cores: Int, runs: [TestRun], processes: [ProcessView]) {
        self.at = Int(at.timeIntervalSince1970 * 1000)
        percent = Int((load * 100).rounded())
        self.runs = runs.map {
            Run(command: $0.command, percent: Int(($0.cpuPercent / Double(max(1, cores))).rounded()),
                pids: TestLoad.ancestry(of: $0.pid, in: processes))
        }
    }
}

/// When the canary scolds: tests are what the Mac is busy with, and that lasts or makes it hot. Once for each run.
public struct TestWatch: Sendable {
    /// Of all cores.
    public static let busy = 0.5
    public static let lasting: Double = 30
    /// Where interoception's thermostat begins to act, too.
    public static let hot = 2
    /// A pause within a run is not its end.
    static let calm: Double = 15
    /// Readings come every 5 s. After a longer gap the Mac slept, and nothing is known about the time between.
    static let gap: Double = 20

    private var busySince: Double?
    private var last: Double?
    private var lastReason: Double?
    private var told: Set<String> = []
    private var called: Set<String> = []
    /// The runs whose agents are to hear of it now. Empty at most readings, and also filled while a full-screen app holds the
    /// bird back: an agent is disturbed by neither.
    public private(set) var calls: [TestRun] = []
    public private(set) var warning: CanaryWarning?

    public init() {}

    /// Whether the load is worth a look at who makes it. Only then command lines are read.
    public mutating func wantsLook(at now: Double, load: Double, heat: Int) -> Bool {
        if let last, now - last > Self.gap { busySince = nil }
        last = now
        busySince = load > Self.busy ? busySince ?? now : nil
        return heat >= Self.hot || busySince.map { now - $0 >= Self.lasting } == true
    }

    /// The runs are the reason when they use at least half of what all processes use, and more than one core.
    public static func areTheReason(_ runs: [TestRun], used: Double) -> Bool {
        let tests = runs.reduce(0) { $0 + $1.cpuPercent }
        return tests >= 100 && tests * 2 >= used
    }

    /// - Parameters:
    ///   - runs: Nil when nobody looked, because the load was not worth it.
    ///   - used: What all processes use, of one core.
    ///   - mayShow: False while a full-screen app is in front. The run is then told later.
    /// - Returns: True when the bird comes now.
    public mutating func step(at now: Double, load: Double, cores: Int, runs: [TestRun]?, used: Double, mayShow: @autoclosure () -> Bool) -> Bool {
        calls = []
        guard let runs, Self.areTheReason(runs, used: used) else {
            if let reason = lastReason, now - reason < Self.calm { return false }
            warning = nil
            lastReason = nil
            return false
        }
        lastReason = now
        warning = CanaryWarning(load: load, cores: cores, runs: runs)
        // Who uses less than a core beside a big run is not the reason.
        let big = runs.filter { $0.seconds >= Self.lasting && $0.cpuPercent >= 100 }
        if !called.isSuperset(of: big.map(Self.key)) {
            calls = big
            called.formUnion(big.map(Self.key))
        }
        // One short test after the other is no long run.
        let new = runs.filter { $0.seconds >= Self.lasting && !told.contains(Self.key($0)) }
        guard !new.isEmpty, mayShow() else { return false }
        told = Set(runs.map(Self.key))
        return true
    }

    private static func key(_ run: TestRun) -> String { "\(run.pid) \(run.command)" }
}

extension LauncherStatus {
    /// The Canaries button.
    public static func canaries(_ warning: CanaryWarning?) -> LauncherStatus {
        guard let warning else { return LauncherStatus(.neutral, "five birds that sing when you click them") }
        return LauncherStatus(.attention, "a bird warns: tests keep the Mac \(warning.percent) % busy")
    }
}
