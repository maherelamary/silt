import Foundation

/// Size history. This is the whole point of the app: one row per item is what
/// turns "this AVD is 18 GB" into "it gained 6 GB in nine days".
///
/// The panel scans every time it opens, so scans within the same hour share a
/// row. Otherwise a busy day would push a month of history out of the file. The
/// exception is a scan that finds something was cleaned up: the row before it
/// stays, because it is the only record of how big things had become.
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

    public func load() -> [Snapshot] { read().rows }

    /// One row, or nil where it makes no sense to this version.
    private struct Row: Decodable {
        let snapshot: Snapshot?
        init(from decoder: Decoder) { snapshot = try? Snapshot(from: decoder) }
    }

    /// A row that cannot be read costs that row, not all of them.
    /// `isDamaged` says that the file holds more than what came out of it.
    private func read() -> (rows: [Snapshot], isDamaged: Bool) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return ([], false) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let rows = try? decoder.decode([Row].self, from: data) else { return ([], true) }
        let snapshots = rows.compactMap(\.snapshot)
        return (snapshots, snapshots.count < rows.count)
    }

    /// Moves a damaged file out of the way before a new one takes its place.
    private func setAside(at date: Date) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let copy = fileURL.deletingLastPathComponent()
            .appendingPathComponent("history-damaged-\(formatter.string(from: date)).json")
        return (try? FileManager.default.moveItem(at: fileURL, to: copy)) != nil
    }

    /// `unread` names the kinds this scan could not list, and `unreadIDs` the
    /// single devices. Their last known sizes are carried over, so a failed
    /// scan does not read as everything having been deleted.
    @discardableResult
    public func record(
        _ items: [DiskItem], unread: Set<ItemKind> = [], unreadIDs: Set<String> = [], at date: Date = Date()
    ) -> [Snapshot] {
        let stored = read()
        var snapshots = stored.rows
        var sizes: [String: Int64] = [:]
        for item in items { sizes[item.id] = item.historyBytes }

        let last = snapshots.last
        var missing = Set<ItemKind>()
        for kind in unread {
            if last == nil || last?.missing?.contains(kind) == true { missing.insert(kind) }
            for (id, bytes) in last?.sizes ?? [:] where id.hasPrefix(kind.idPrefix) { sizes[id] = bytes }
        }
        for id in unreadIDs {
            if let bytes = last?.sizes[id] {
                sizes[id] = bytes
            } else if let kind = ItemKind(id: id) {
                missing.insert(kind)
            }
        }

        if let last, Self.hour(last.takenAt) == Self.hour(date), !Self.isCleanup(from: last.sizes, to: sizes) {
            snapshots.removeLast()
        }
        snapshots.append(Snapshot(takenAt: date, sizes: sizes, missing: missing.isEmpty ? nil : missing))

        if snapshots.count > maximumSnapshots {
            snapshots.removeFirst(snapshots.count - maximumSnapshots)
        }
        // Without a copy of the damaged file, better no new row than no history.
        if !stored.isDamaged || setAside(at: date) { save(snapshots) }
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

    private static func hour(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 3600).rounded(.down))
    }

    /// Whether anything shrank or went away by more than devices do by
    /// themselves.
    private static func isCleanup(from old: [String: Int64], to new: [String: Int64]) -> Bool {
        old.contains { id, bytes in bytes - (new[id] ?? 0) >= 100_000_000 }
    }

    // MARK: - Reading growth out of the history

    /// Change in everything on disk, deleted items included.
    ///
    /// Adding up each surviving item's growth is not the same thing: it never
    /// sees what was deleted, and reports growth while the total is falling.
    ///
    /// Only rows that cover the same kinds are compared. Otherwise simulators
    /// that could not be read at first would count as growth later.
    public static func netChange(
        in snapshots: [Snapshot],
        days: Int,
        now: Date = Date()
    ) -> SizeChange? {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        guard let newest = snapshots.last else { return nil }
        let window = snapshots.filter { $0.takenAt >= cutoff && $0.missing == newest.missing }
        guard window.count >= 2, let oldest = window.first else { return nil }
        let change = newest.sizes.values.reduce(0, +) - oldest.sizes.values.reduce(0, +)
        return SizeChange(bytes: change, seconds: newest.takenAt.timeIntervalSince(oldest.takenAt))
    }

    /// Change in bytes for one item against the oldest snapshot inside the
    /// window. Returns nil when there is no snapshot old enough to compare to.
    ///
    /// `start` is when the item was made, where that is known. Rows from before
    /// it are about an earlier one with the same id. Looking for a gap in the
    /// rows instead would miss one that was replaced between two scans.
    public static func growth(
        for id: String,
        in snapshots: [Snapshot],
        days: Int,
        since start: Date? = nil,
        now: Date = Date()
    ) -> SizeChange? {
        let cutoff = max(now.addingTimeInterval(-Double(days) * 86_400), start ?? .distantPast)
        let window = snapshots.filter { $0.takenAt >= cutoff && $0.sizes[id] != nil }
        guard let oldest = window.first, let newest = window.last,
              let from = oldest.sizes[id], let to = newest.sizes[id],
              window.count >= 2 else { return nil }

        return SizeChange(bytes: to - from, seconds: newest.takenAt.timeIntervalSince(oldest.takenAt))
    }

    /// One item's size over time, oldest first, thinned evenly by time.
    ///
    /// Scans bunch up on the days the panel was open. Thinning by position
    /// would draw one busy afternoon as most of the month. Where several scans
    /// share a slot the largest stands for them, so the peak is never lost.
    /// `start` is the same as for `growth`. `extra` is what the history leaves
    /// out of this item, so that the line ends at the size shown for it.
    public static func points(
        for id: String,
        in snapshots: [Snapshot],
        days: Int,
        maximumPoints: Int,
        since start: Date? = nil,
        adding extra: Int64 = 0,
        now: Date = Date()
    ) -> [SizePoint] {
        let cutoff = max(now.addingTimeInterval(-Double(days) * 86_400), start ?? .distantPast)
        let all = snapshots.compactMap { snapshot -> SizePoint? in
            guard snapshot.takenAt >= cutoff, let bytes = snapshot.sizes[id] else { return nil }
            return SizePoint(date: snapshot.takenAt, bytes: bytes + extra)
        }
        guard maximumPoints > 2, all.count > maximumPoints, let first = all.first, let last = all.last
        else { return all }

        let slots = maximumPoints - 2
        let span = max(1, last.date.timeIntervalSince(first.date))
        var middle: [Int: SizePoint] = [:]
        for point in all.dropFirst().dropLast() {
            let position = point.date.timeIntervalSince(first.date) / span
            let slot = min(slots - 1, Int(position * Double(slots)))
            if let kept = middle[slot], kept.bytes > point.bytes { continue }
            middle[slot] = point
        }
        return [first] + middle.keys.sorted().compactMap { middle[$0] } + [last]
    }
}

public struct SizePoint: Sendable, Equatable {
    public let date: Date
    public let bytes: Int64

    public init(date: Date, bytes: Int64) {
        self.date = date
        self.bytes = bytes
    }
}
