import Foundation

/// Something that could be deleted without missing it, and why.
public struct Suggestion: Identifiable, Sendable {
    public let item: DiskItem
    public let reason: String

    public var id: String { item.id }
}

/// Questions about how the scanned items depend on each other.
public enum Inventory {

    /// A simulator nobody has started for this long is not in active use.
    static let idleDays = 14

    /// Every device that needs this runtime or system image.
    public static func dependents(of base: DiskItem, in items: [DiskItem]) -> [DiskItem] {
        guard base.isBase, let key = base.baseKey else { return [] }
        return items.filter { !$0.isBase && $0.baseKey == key }.sorted { $0.bytes > $1.bytes }
    }

    /// The runtime or system image a device is built on.
    public static func base(of device: DiskItem, in items: [DiskItem]) -> DiskItem? {
        guard !device.isBase, let key = device.baseKey else { return nil }
        return items.first { $0.isBase && $0.baseKey == key }
    }

    /// Two builds of one runtime can be installed side by side. Devices carry
    /// on with the other one, so deleting either breaks nothing, as long as
    /// the other one works.
    public static func hasAlternative(to base: DiskItem, in items: [DiskItem]) -> Bool {
        guard base.isBase, let key = base.baseKey else { return false }
        return items.contains { $0.isBase && $0.baseKey == key && $0.id != base.id && $0.isReady }
    }

    /// "Used by 9 simulators", "Used by Pixel Tablet", "Not used by anything".
    public static func usage(of base: DiskItem, in items: [DiskItem]) -> String {
        if base.isBeingDeleted { return "Being deleted" }
        let devices = dependents(of: base, in: items)
        if devices.isEmpty, !base.isUsageKnown { return "Could not check what uses it" }
        guard let first = devices.first else { return "Not used by anything" }
        let allEmpty = devices.allSatisfy(\.isEmpty)
        if devices.count == 1 {
            return "Used by \(first.name)" + (allEmpty ? ", which is empty" : "")
        }
        let noun = base.platform == .ios ? "simulators" : "emulators"
        return "Used by \(devices.count) \(allEmpty ? "empty " : "")\(noun)"
    }

    /// Why nobody can say what needs this runtime or system image.
    public static func unknownUsage(of base: DiskItem, in items: [DiskItem]) -> String {
        let unclear = items.filter { $0.platform == base.platform && !$0.isBaseKnown }
        guard !unclear.isEmpty else { return "Could not check just now. Scan again to find out." }
        return "Could not read what \(names(of: unclear)) runs on. It might be this."
    }

    /// Set when another emulator lives in the same folder, as after copying an
    /// .ini by hand. Whatever is done to one is then done to both. They read
    /// the same settings, so the .ini is all that tells them apart.
    public static func sharedFolderNote(of item: DiskItem, in items: [DiskItem]) -> String? {
        guard item.kind == .emulator else { return nil }
        let others = items.filter { $0.kind == .emulator && $0.id != item.id && $0.path == item.path }
        guard !others.isEmpty else { return nil }
        let files = others.map { other in
            other.iniPath.map { ($0 as NSString).lastPathComponent } ?? other.name
        }
        return "\(files.sorted().joined(separator: ", ")) \(files.count == 1 ? "points" : "point") to the same folder, "
            + "so this would change more than one emulator. Delete the .ini file you do not need first."
    }

    /// "iPhone Duo (2), iPad mini and 3 more"
    public static func names(of devices: [DiskItem], limit: Int = 3) -> String {
        var counts: [(name: String, count: Int)] = []
        for device in devices {
            if let index = counts.firstIndex(where: { $0.name == device.name }) {
                counts[index].count += 1
            } else {
                counts.append((device.name, 1))
            }
        }
        let shown = counts.prefix(limit).map { $0.count > 1 ? "\($0.name) (\($0.count))" : $0.name }
        let hidden = counts.dropFirst(limit).reduce(0) { $0 + $1.count }
        return shown.joined(separator: ", ") + (hidden > 0 ? " and \(hidden) more" : "")
    }

    /// Items nothing depends on, plus downloads kept only by simulators that
    /// are empty and have not been started lately. The second kind is "in use"
    /// on paper, which is how several gigabytes go unnoticed.
    ///
    /// A download that has just arrived looks exactly the same: its simulators
    /// are empty and were never opened. `hasBeenHere` is what tells them apart.
    public static func suggestions(
        in items: [DiskItem],
        history: [Snapshot] = [],
        now: Date = Date()
    ) -> [Suggestion] {
        let cutoff = now.addingTimeInterval(-Double(idleDays) * 86_400)

        return items.compactMap { item -> Suggestion? in
            guard item.isUsageKnown, item.isDeletable, !item.isBeingDeleted else { return nil }
            let isOld = hasBeenHere(item, since: cutoff, history: history)

            if item.isOrphan, !item.isRunning {
                if item.isBase, isOld == false { return nil }
                return Suggestion(item: item, reason: item.orphanReason ?? "Nothing uses it")
            }

            let devices = dependents(of: item, in: items)
            let isIdle = ([item] + devices).allSatisfy { ($0.lastUsed ?? .distantPast) < cutoff }
            guard !devices.isEmpty, devices.allSatisfy(\.isEmpty), isIdle else { return nil }

            // Never opened is not the same as not opened for two weeks, so
            // something has to show that it has been here that long.
            guard isOld == true || ([item] + devices).contains(where: { $0.lastUsed != nil }) else { return nil }
            return Suggestion(item: item, reason: usage(of: item, in: items))
        }
        .sorted { $0.item.bytes > $1.item.bytes }
    }

    /// Whether something was already here at `date`. nil when nothing tells.
    ///
    /// The history knows best, except about what was there when it began. Then
    /// the date on disk decides. That one is only second choice because an
    /// update of the same download renews it.
    private static func hasBeenHere(_ item: DiskItem, since date: Date, history: [Snapshot]) -> Bool? {
        // Only the latest stay counts: the same download can go and come back.
        let stay = history.reversed().prefix {
            $0.sizes[item.id] != nil || $0.missing?.contains(item.kind) == true
        }
        if let start = stay.last?.takenAt {
            if start < date { return true }
            if stay.count < history.count { return false }
        }
        return item.addedAt.map { $0 < date }
    }
}
