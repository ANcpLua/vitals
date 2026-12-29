import Foundation

/// The guard that holds Vitals to its limit from outside (`core/guard`), as Vitals sees it.
public enum GuardState: Equatable, Sendable {
    case on(GuardReport)
    /// It is installed and says nothing, as in the first seconds or when something ended it.
    case silent
    case none

    /// - Parameter installed: Whether its files are there. A guard that somebody only tries out by hand has none.
    public init(installed: Bool, report: GuardReport?) {
        self = !installed ? .none : report.map(GuardState.on) ?? .silent
    }

    /// What the window and `vitals guard` say.
    public var title: String {
        switch self {
        case .on: "The guard is on."
        case .silent: "The guard is installed, but it says nothing."
        case .none: "There is no guard."
        }
    }

    public var detail: String {
        switch self {
        case .on(let report): "It ends Vitals when it uses far too much. \(report.text)."
        case .silent: "It writes at least once a minute, so it does not run now."
        case .none: "Nothing limits Vitals from outside. To put it back, run this in the folder of Vitals: \(GuardRemoval.wayBack)"
        }
    }
}

/// Taking the guard out. It belongs to root, so macOS asks for the password of an administrator, in its own dialog.
/// Vitals never sees that password.
public enum GuardRemoval {
    public static let label = "dev.ancplua.vitals-guard"
    public static let tool = "/Library/PrivilegedHelperTools/\(label)"
    public static let plist = "/Library/LaunchDaemons/\(label).plist"
    static let stateFile = "/var/run/vitals-guard.state"
    /// No button for it: as root it would build from a folder in which every program of this user can write.
    public static let wayBack = "sudo core/install-guard.sh"

    /// The steps of `core/install-guard.sh --remove`, which the selftest compares. They are written out, because what
    /// runs as root must not come from a file that every program of this user can change.
    static let steps = [
        "/bin/launchctl bootout system/\(label) 2>/dev/null",
        "/bin/rm -f \(plist) \(tool) \(stateFile)"
    ]

    /// What macOS shows above the password.
    static let prompt = "Vitals wants to remove its guard. After that nothing limits Vitals from outside."

    /// For `/usr/bin/osascript`.
    public static let arguments = [
        "-e", "do shell script \"\(steps.joined(separator: "; "))\" with prompt \"\(prompt)\" with administrator privileges"
    ]

    public enum Outcome: Equatable, Sendable {
        case removed, cancelled
        case failed(String)

        /// Nil when there is nothing to add to the state.
        public var text: String? {
            switch self {
            case .removed: nil
            case .cancelled: "Not removed: you cancelled it."
            case .failed(let reason): "Not removed: \(reason)"
            }
        }
    }

    /// - Parameters:
    ///   - error: What osascript wrote to stderr. The words are in the language of the Mac, the number at the end is not.
    ///   - installed: Whether the guard's files are still there. They decide, whatever osascript says.
    public static func outcome(error: String, installed: Bool) -> Outcome {
        guard installed else { return .removed }
        if error.contains("(-128)") { return .cancelled }
        let words = error.split(separator: "execution error: ").last.map(String.init) ?? ""
        let reason = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(reason.isEmpty ? "macOS gave no reason." : reason)
    }
}

extension LauncherStatus {
    public static func guarding(_ state: GuardState) -> LauncherStatus {
        switch state {
        case .on(let report): LauncherStatus(.good, "on · \(report.text)")
        case .silent: LauncherStatus(.attention, "installed, but it says nothing")
        case .none: LauncherStatus(.off, "no guard, nothing limits Vitals from outside")
        }
    }
}
