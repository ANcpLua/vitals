/// Lid, power and display facts the awake policy decides on. Read by the
/// kernel every tick; pure here.
public struct PowerContext: Sendable, Equatable, Codable {
    public enum Source: String, Sendable, Codable {
        case ac
        case battery
        case unknown
    }

    /// `AppleClamshellState`: the lid is physically closed.
    public let lidClosed: Bool
    /// `AppleClamshellCausesSleep`: closing the lid sleeps the Mac right now.
    /// macOS clears it on AC with an external display; any process can clear
    /// it through `kPMSetClamshellSleepState` on `IOPMrootDomain`, which is
    /// what `AwakeAssertions` does when the decision asks for it.
    public let lidClosesSleep: Bool
    public let source: Source
    public let externalDisplays: Int
    /// Charge of the internal battery in percent, nil on a Mac without one.
    public let batteryPercent: Int?
    /// `IOPSGetBatteryWarningLevel` is above none: macOS shows its low battery
    /// warning, which it derives from the remaining runtime (20 minutes or
    /// less), not from a percentage.
    public let lowBatteryWarning: Bool

    public init(
        lidClosed: Bool,
        lidClosesSleep: Bool,
        source: Source,
        externalDisplays: Int,
        batteryPercent: Int? = nil,
        lowBatteryWarning: Bool = false
    ) {
        self.lidClosed = lidClosed
        self.lidClosesSleep = lidClosesSleep
        self.source = source
        self.externalDisplays = externalDisplays
        self.batteryPercent = batteryPercent
        self.lowBatteryWarning = lowBatteryWarning
    }
}

/// What the user asked for. Persisted, re-applied on every tick, so a
/// restart of Vitals re-establishes the same assertions instead of
/// dropping the external display.
public enum AwakeMode: String, Sendable, CaseIterable, Codable {
    case off
    /// Hold system and display awake unconditionally.
    case always
    /// Hold only while the lid is closed: the clamshell case.
    case lidClosed
    /// Hold only while an external display is attached.
    case externalDisplay

    public var title: String {
        switch self {
        case .off: "Off"
        case .always: "Always"
        case .lidClosed: "While the lid is closed"
        case .externalDisplay: "While an external display is attached"
        }
    }
}

public struct AwakeDecision: Sendable, Equatable {
    /// Hold `PreventUserIdleSystemSleep`.
    public let holdSystem: Bool
    /// Hold `PreventUserIdleDisplaySleep`. On battery with no external
    /// display it is left free, so the built-in screen can go dark while the
    /// Mac keeps working.
    public let holdDisplay: Bool
    /// Keep the kernel's clamshell-sleep flag cleared so closing the lid does
    /// not sleep the Mac, on battery included. Armed ahead of the lid close:
    /// the kernel decides at the moment the lid shuts.
    public let overrideLidSleep: Bool
    /// One line for the menu: what is held and why, or why it cannot work.
    public let reason: String
    /// True when the mode wants to hold but the OS will sleep anyway.
    public let warning: Bool

    public init(holdSystem: Bool, holdDisplay: Bool, overrideLidSleep: Bool, reason: String, warning: Bool) {
        self.holdSystem = holdSystem
        self.holdDisplay = holdDisplay
        self.overrideLidSleep = overrideLidSleep
        self.reason = reason
        self.warning = warning
    }

    public var holdsAnything: Bool { holdSystem || holdDisplay || overrideLidSleep }
}

public enum Awake {
    /// Battery charge in percent at or below which nothing is held on battery.
    public static let defaultBatteryFloor = 10

    /// Why the battery ends the hold, or nil while it does not. Only on
    /// battery, never on AC or without a battery reading. A floor of 0 turns
    /// the rule off, the macOS warning included.
    public static func batteryRelease(context: PowerContext, floor: Int) -> String? {
        guard floor > 0, context.source == .battery else { return nil }
        if let percent = context.batteryPercent, percent <= floor { return "at or below \(floor)%" }
        return context.lowBatteryWarning ? "macOS low battery warning" : nil
    }

    public static func decide(
        mode: AwakeMode,
        context: PowerContext,
        batteryFloor: Int = defaultBatteryFloor
    ) -> AwakeDecision {
        // `hold` keeps the idle assertions; `override` keeps a closed lid from
        // sleeping the Mac. The override is armed before the lid closes, since
        // the kernel decides at the moment it shuts, and the lid and display
        // modes arm it only with an external display attached, so a closed
        // lid in a bag still sleeps. Always means always, down to the
        // battery floor.
        let hold: Bool
        let override: Bool
        switch mode {
        case .off:
            hold = false
            override = false
        case .always:
            hold = true
            override = true
        case .lidClosed:
            hold = context.lidClosed
            override = context.externalDisplays > 0
        case .externalDisplay:
            hold = context.externalDisplays > 0
            override = hold
        }
        // A low battery ends every hold, the lid override included: with the
        // lid closed the kernel then sleeps the Mac at once, and with it open
        // only Vitals' own assertions are gone.
        if hold || override, let why = batteryRelease(context: context, floor: batteryFloor) {
            return AwakeDecision(
                holdSystem: false,
                holdDisplay: false,
                overrideLidSleep: false,
                reason: "released · \(describe(context)) · \(why)",
                warning: true
            )
        }
        let holdDisplay = hold && !(context.source == .battery && context.externalDisplays == 0)
        let detail = describe(context) + (hold && !holdDisplay ? " · display may sleep" : "")
        let state = switch (hold, override) {
        case (false, false): mode == .off ? "off" : "idle · \(detail)"
        case (false, true): "armed · \(detail)"
        case (true, true): "holding · \(detail)"
        case (true, false): "holding · \(detail) · lid close sleeps without a display"
        }
        return AwakeDecision(
            holdSystem: hold,
            holdDisplay: holdDisplay,
            overrideLidSleep: override,
            reason: state,
            warning: hold && !override
        )
    }

    public static func describe(_ context: PowerContext) -> String {
        var parts = [context.lidClosed ? "lid closed" : "lid open"]
        switch context.source {
        case .ac: parts.append("AC")
        case .battery: parts.append(context.batteryPercent.map { "battery \($0)%" } ?? "battery")
        case .unknown: break
        }
        parts.append(context.externalDisplays == 1 ? "1 external display" : "\(context.externalDisplays) external displays")
        return parts.joined(separator: " · ")
    }
}
