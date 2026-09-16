import Foundation

public enum Format {

    /// Fixed precision per unit, so the hero number does not jitter between
    /// two and three significant digits as it grows. Decimal units, matching
    /// what Finder reports.
    public static func bytes(_ value: Int64) -> String {
        let amount = Double(max(0, value))
        let kb = 1000.0, mb = kb * 1000, gb = mb * 1000, tb = gb * 1000

        if amount >= tb { return String(format: "%.2f TB", amount / tb) }
        if amount >= gb { return String(format: "%.1f GB", amount / gb) }
        if amount >= mb { return String(format: "%.0f MB", amount / mb) }
        if amount >= kb { return String(format: "%.0f KB", amount / kb) }
        return "\(max(0, value)) B"
    }

    /// Signed, for a change against a named period: "+6.2 GB".
    public static func delta(_ value: Int64) -> String {
        if value == 0 { return "no change" }
        // Clamped before negating: abs(Int64.min) is a trap, not a value.
        let magnitude = abs(max(value, -Int64.max))
        return (value > 0 ? "+" : "-") + bytes(magnitude)
    }

    public static func relativeTime(since date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        if seconds < 86_400 { return "\(seconds / 3600) h ago" }
        return "\(seconds / 86_400) d ago"
    }

    public static func duration(minutes: Int) -> String {
        if minutes < 1 { return "under a minute" }
        if minutes == 1 { return "about a minute" }
        if minutes < 60 { return "about \(minutes) min" }
        return "about \(minutes / 60) h"
    }
}
