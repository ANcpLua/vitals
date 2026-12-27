import Foundation

/// Shared token count and context-window share formatting for Claude and Gemini sessions.
public enum TokenFormat {
    /// Decimal 1M-token context window of the Claude sessions. agy has its own (`GeminiSession.contextWindow`).
    public static let defaultContextWindow = 1_000_000

    /// A token count as a transcript gives it, held to what a count can be. Other programs write those files, and
    /// Swift ends the app when a sum overflows; launchd would then start it into the same line again.
    public static func read(_ value: Any?) -> Int {
        guard let number = value as? NSNumber else { return 0 }
        return min(max(0, number.intValue), 1_000_000_000_000)
    }

    /// Compact decimal token count. Each threshold is where the smaller unit would print
    /// as the next one ("1000k", "10.0k", "1000").
    public static func count(_ value: Double) -> String {
        if value >= 999_500 { return String(format: "%.1fM", value / 1_000_000) }
        if value >= 9_950 { return String(format: "%.0fk", value / 1_000) }
        if value >= 999.5 { return String(format: "%.1fk", value / 1_000) }
        return String(format: "%.0f", value)
    }

    /// Nearest whole percentage of `window` used by `tokens` (decimal base), or nil when `window <= 0`.
    public static func contextPercent(_ tokens: Int, window: Int = defaultContextWindow) -> Int? {
        guard window > 0 else { return nil }
        let clamped = max(0, tokens)
        return Int((Double(clamped) * 100 / Double(window)).rounded())
    }

    /// Token count paired with its percentage share: e.g. `"356k (36%)"`.
    public static func contextWithPercent(_ tokens: Int, window: Int = defaultContextWindow) -> String {
        let formatted = count(Double(tokens))
        guard let percent = contextPercent(tokens, window: window) else { return formatted }
        return "\(formatted) (\(percent)%)"
    }

    /// Compact row context text: e.g. `"356k (36%) ctx"`.
    public static func shortContext(_ tokens: Int, window: Int = defaultContextWindow) -> String {
        "\(contextWithPercent(tokens, window: window)) ctx"
    }
}
