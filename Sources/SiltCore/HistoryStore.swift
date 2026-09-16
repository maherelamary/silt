import Foundation

/// Append-only size history. This is the whole point of the app: one row per
/// item per scan is what turns "this AVD is 18 GB" into "it gained 6 GB in
/// nine days".
///
/// JSON is deliberate for now - a few dozen items times a few hundred scans is
/// tiny. Swap in SQLite when per-item retention outgrows one file.
public struct HistoryStore: Sendable {

    public let fileURL: URL
    public let maximumSnapshots: Int

    public init(directory: URL? = nil, maximumSnapshots: Int = 500) {
        let applicationSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let base = directory ?? applicationSupport.appendingPathComponent("Silt", isDirectory: true)
        self.fileURL = base.appendingPathComponent("history.json")
        self.maximumSnapshots = maximumSnapshots
    }

    public func load() -> [Snapshot] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Snapshot].self, from: data)) ?? []
    }

    @discardableResult
    public func record(_ items: [DiskItem], at date: Date = Date()) -> [Snapshot] {
        var snapshots = load()
        var sizes: [String: Int64] = [:]
        for item in items { sizes[item.id] = item.bytes }
        snapshots.append(Snapshot(takenAt: date, sizes: sizes))

        if snapshots.count > maximumSnapshots {
            snapshots.removeFirst(snapshots.count - maximumSnapshots)
        }
        save(snapshots)
        return snapshots
    }

    private func save(_ snapshots: [Snapshot]) {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshots) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Reading growth out of the history

    /// Change in bytes for one item against the oldest snapshot inside the
    /// window. Returns nil when there is no snapshot old enough to compare to.
    public static func growth(
        for id: String,
        in snapshots: [Snapshot],
        days: Int,
        now: Date = Date()
    ) -> (bytes: Int64, days: Int)? {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let window = snapshots.filter { $0.takenAt >= cutoff && $0.sizes[id] != nil }
        guard let oldest = window.first, let newest = window.last,
              let from = oldest.sizes[id], let to = newest.sizes[id],
              window.count >= 2 else { return nil }

        let elapsed = max(1, Int(newest.takenAt.timeIntervalSince(oldest.takenAt) / 86_400))
        return (to - from, elapsed)
    }

    /// Evenly sampled points for a sparkline, oldest first.
    public static func series(
        for id: String,
        in snapshots: [Snapshot],
        maximumPoints: Int = 12
    ) -> [Int64] {
        let values = snapshots.compactMap { $0.sizes[id] }
        guard maximumPoints > 1 else { return Array(values.suffix(1)) }
        guard values.count > maximumPoints else { return values }

        let step = Double(values.count - 1) / Double(maximumPoints - 1)
        return (0..<maximumPoints).map { index in
            let position = Int((Double(index) * step).rounded())
            return values[min(position, values.count - 1)]
        }
    }
}
