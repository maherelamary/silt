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

    /// "12.9 GB less than 30 days ago". Small wobbles are not worth a number.
    public static func change(_ value: Int64, over seconds: TimeInterval) -> String {
        let ago = ago(seconds)
        if value == 0 { return "The same as \(ago)" }
        if abs(max(value, -Int64.max)) < 50_000_000 { return "About the same as \(ago)" }
        return "\(bytes(abs(max(value, -Int64.max)))) \(value < 0 ? "less" : "more") than \(ago)"
    }

    /// "20 minutes ago", "3 hours ago", "yesterday", "9 days ago".
    private static func ago(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return minutes == 1 ? "a minute ago" : "\(minutes) minutes ago" }
        let hours = Int((seconds / 3600).rounded())
        if hours < 24 { return hours == 1 ? "an hour ago" : "\(hours) hours ago" }
        let days = Int((seconds / 86_400).rounded())
        return days == 1 ? "yesterday" : "\(days) days ago"
    }

    /// "today", "22 Dec", or with the year once that is ambiguous.
    public static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        let recent = now.timeIntervalSince(date) < 300 * 86_400
        formatter.setLocalizedDateFormatFromTemplate(recent ? "d MMM" : "d MMM yyyy")
        return formatter.string(from: date)
    }

    public static func duration(minutes: Int) -> String {
        if minutes < 1 { return "under a minute" }
        if minutes == 1 { return "about a minute" }
        if minutes < 60 { return "about \(minutes) min" }
        return "about \(minutes / 60) h"
    }
}

extension String {
    /// For joining a sentence onto a name: "iOS 27.2: used by 2 simulators".
    public var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
