/// Lets one piece of work after the other run, in the order they came.
///
/// Vitals counts for the guard with every program it starts. `agy usage` holds 152 MB and `brew outdated` 81 MB
/// (2026-12-26), and with both at once Vitals stood at 461 of its 500 MB right after the menu had opened.
public actor OneAtATime {
    /// The programs that hold a lot of memory for a few seconds. Each has a time limit of its own.
    public static let largePrograms = OneAtATime()

    private var last: Task<Void, Never>?

    public init() {}

    public func run<Result: Sendable>(_ work: @escaping @Sendable () async -> Result) async -> Result {
        let before = last
        let turn = Task.detached(priority: .utility) {
            await before?.value
            return await work()
        }
        last = Task.detached { _ = await turn.value }
        return await turn.value
    }
}
