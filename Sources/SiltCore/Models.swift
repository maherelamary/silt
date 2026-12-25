import Foundation

public enum Platform: String, Codable, Sendable {
    case ios
    case android
}

public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case simulator      // an iOS simulator device
    case emulator       // an Android AVD
    case runtime        // an iOS simulator runtime
    case systemImage    // an Android system image

    /// What every id of this kind starts with.
    public var idPrefix: String {
        switch self {
        case .simulator: return "sim:"
        case .emulator: return "avd:"
        case .runtime: return "runtime:"
        case .systemImage: return "sysimg:"
        }
    }

    init?(id: String) {
        guard let kind = Self.allCases.first(where: { id.hasPrefix($0.idPrefix) }) else { return nil }
        self = kind
    }
}

/// What a device looks like, so the panel can show the right icon.
public enum FormFactor: String, Codable, Sendable {
    case phone, tablet, foldable, watch, tv, headset
}

/// One thing on disk that Silt tracks. `id` must be stable across scans -
/// the history table is keyed on it.
public struct DiskItem: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let detail: String
    public let platform: Platform
    public let kind: ItemKind
    public let path: String

    /// Everything this item occupies, logs included.
    public var bytes: Int64

    /// The part of `bytes` that is logs sitting outside the item's own folder.
    /// Tracked separately because neither erasing nor deleting a simulator
    /// removes them, so a "frees N" claim must subtract this.
    public var logBytes: Int64

    public var isRunning: Bool
    public var isOrphan: Bool
    public var orphanReason: String?

    /// Ties devices to what they are built on. A device carries the key of the
    /// runtime or system image it needs; a runtime or system image carries the
    /// key it provides. Matching keys mean one stops working without the other.
    public var baseKey: String?

    /// The part of `bytes` that the history leaves out, so that a new row can
    /// be compared with the ones before it. For a simulator that is what
    /// simctl does not count: the history has always held simctl's number.
    public var notInHistory: Int64

    /// Build string of a runtime. Two runtimes can share a version.
    public var build: String?

    /// What simctl says about a runtime: "Ready", "Unusable", "Deleting" and
    /// so on. nil for everything else, and where simctl does not say.
    public var state: String?

    /// False for a runtime that simctl says cannot be deleted, and for a system
    /// image whose folder may be more than that.
    public var isDeletable: Bool

    /// Why not, where Silt is the one who says so.
    public var undeletableReason: String?

    /// False for a runtime or system image while the devices that might run on
    /// it could not be listed. "Nothing uses it" would then be a guess.
    public var isUsageKnown: Bool

    /// False for an emulator whose settings do not say, or cannot be read to
    /// say, which system image it needs. Any of them might be the one.
    public var isBaseKnown: Bool

    /// The `.ini` file that makes a folder an emulator. It can sit somewhere
    /// else than the folder, and goes when the emulator is deleted.
    public var iniPath: String?

    /// Links that lead to `path`, as after moving the folder to another disk.
    /// They go when it is deleted: no emulator can be made where one is left.
    public var links: [String]

    /// When a runtime or system image was put on this disk, or an emulator was
    /// made. The id of an emulator is its name, which the next one can have
    /// too, so sizes from before this are not its own. nil for a simulator:
    /// its id is never used again.
    public var addedAt: Date?

    /// When the `.ini` file was made. An emulator made over an earlier one can
    /// keep its folder, date and all, but it gets a new `.ini`.
    public var iniAddedAt: Date?

    /// When the device or runtime was last started, where that is known.
    public var lastUsed: Date?

    public var form: FormFactor

    public init(
        id: String,
        name: String,
        detail: String,
        platform: Platform,
        kind: ItemKind,
        path: String,
        bytes: Int64,
        logBytes: Int64 = 0,
        notInHistory: Int64 = 0,
        isRunning: Bool = false,
        isOrphan: Bool = false,
        orphanReason: String? = nil,
        baseKey: String? = nil,
        build: String? = nil,
        state: String? = nil,
        isDeletable: Bool = true,
        undeletableReason: String? = nil,
        isUsageKnown: Bool = true,
        isBaseKnown: Bool = true,
        iniPath: String? = nil,
        links: [String] = [],
        addedAt: Date? = nil,
        iniAddedAt: Date? = nil,
        lastUsed: Date? = nil,
        form: FormFactor = .phone
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.platform = platform
        self.kind = kind
        self.path = path
        self.bytes = bytes
        self.logBytes = logBytes
        self.notInHistory = notInHistory
        self.isRunning = isRunning
        self.isOrphan = isOrphan
        self.orphanReason = orphanReason
        self.baseKey = baseKey
        self.build = build
        self.state = state
        self.isDeletable = isDeletable
        self.undeletableReason = undeletableReason
        self.isUsageKnown = isUsageKnown
        self.isBaseKnown = isBaseKnown
        self.iniPath = iniPath
        self.links = links
        self.addedAt = addedAt
        self.iniAddedAt = iniAddedAt
        self.lastUsed = lastUsed
        self.form = form
    }

    /// The size the history keeps for this item.
    public var historyBytes: Int64 { bytes - notInHistory }

    /// Runtimes and system images are downloads that devices run on. They have
    /// a fixed size and are never "running" themselves.
    public var isBase: Bool { kind == .runtime || kind == .systemImage }

    public var isReady: Bool { state == nil || state == "Ready" }

    /// simctl deletes runtimes in the background, so one stays listed for a
    /// while after it was deleted.
    public var isBeingDeleted: Bool { state == "Deleting" }

    /// A simulator with nothing in it: never booted, or erased since. A fresh
    /// one sits at about 18 MB, so anything under this holds no real data.
    public var isEmpty: Bool {
        kind == .simulator && !isRunning && bytes - logBytes < 50_000_000
    }

    /// nil for everything but an emulator.
    public var emulatorIdentity: EmulatorIdentity? {
        guard kind == .emulator else { return nil }
        return EmulatorIdentity(folder: path, folderMade: addedAt, ini: iniPath, iniMade: iniAddedAt)
    }

    /// The same runtime or system image when nobody can say what needs it. It
    /// no longer counts as unused then.
    func withUnknownUsage() -> DiskItem {
        guard isBase else { return self }
        var item = self
        item.isUsageKnown = false
        item.isOrphan = false
        item.orphanReason = nil
        return item
    }
}

/// What tells an emulator from a later one with the same name. The id does not,
/// because it is the name, and the later one usually gets the same folder too.
public struct EmulatorIdentity: Sendable, Equatable {
    public let folder: String
    public let folderMade: Date?
    public let ini: String?
    public let iniMade: Date?

    /// An `.ini` that has gone since does not make it another emulator.
    public func isSame(as current: EmulatorIdentity) -> Bool {
        folder == current.folder && folderMade == current.folderMade
            && (current.ini == nil || (ini == current.ini && iniMade == current.iniMade))
    }

    /// Asks the disk rather than a scan, so it also covers an emulator that is
    /// no longer listed. What has gone cannot be anyone else's.
    var isStillOnDisk: Bool {
        func isUntouched(_ path: String, made: Date?) -> Bool {
            !FileManager.default.fileExists(atPath: path) || DiskUsage.created(atPath: path) == made
        }
        return isUntouched(folder, made: folderMade) && (ini.map { isUntouched($0, made: iniMade) } ?? true)
    }
}

/// What a scan found, and what it could not read. "Could not list the
/// simulators" and "there are no simulators" call for opposite reactions, so
/// they must never look the same.
public struct ScanResult: Sendable {
    public var items: [DiskItem]

    /// Kinds that could not be listed. `items` holds none of these.
    public var unread: Set<ItemKind>

    /// Single devices that are known to exist but could not be read, such as
    /// an emulator on a disk that is not connected. Not in `items` either.
    public var unreadIDs: Set<String>

    public init(items: [DiskItem] = [], unread: Set<ItemKind> = [], unreadIDs: Set<String> = []) {
        self.items = items
        self.unread = unread
        self.unreadIDs = unreadIDs
    }

    public func isUnread(_ item: DiskItem) -> Bool {
        unread.contains(item.kind) || unreadIDs.contains(item.id)
    }

    /// `items` brought up to date with this list of one platform's devices:
    /// which of them are running, and which are gone. Sizes stay as they were,
    /// because listing devices does not measure them.
    public func updating(_ items: [DiskItem], on platform: Platform) -> [DiskItem] {
        let isRunning = Dictionary(self.items.map { ($0.id, $0.isRunning) }, uniquingKeysWith: { $0 || $1 })
        return items.compactMap { item in
            guard item.platform == platform, !item.isBase, !isUnread(item) else { return item }
            guard let isRunning = isRunning[item.id] else { return nil }
            var item = item
            item.isRunning = isRunning
            return item
        }
    }

    /// Fills the gaps with what was last known. A runtime or system image kept
    /// that way no longer counts as unused, because nobody has checked.
    public func filled(from previous: [DiskItem]) -> [DiskItem] {
        let kept = previous.filter(isUnread).map { $0.withUnknownUsage() }
        return (items + kept).sorted { $0.bytes > $1.bytes }
    }
}

/// One scan, stored so growth can be computed later. This is the whole data
/// model behind "grew 6.2 GB in nine days".
public struct Snapshot: Codable, Sendable {
    public let takenAt: Date
    public let sizes: [String: Int64]

    /// Kinds that could not be read and had no earlier size to fall back on.
    /// nil when the row is complete, which is also what older files say.
    public let missing: Set<ItemKind>?

    public init(takenAt: Date, sizes: [String: Int64], missing: Set<ItemKind>? = nil) {
        self.takenAt = takenAt
        self.sizes = sizes
        self.missing = missing
    }
}

/// How much a size changed, and over how long.
public struct SizeChange: Sendable, Equatable {
    public let bytes: Int64
    public let seconds: TimeInterval

    public init(bytes: Int64, seconds: TimeInterval) {
        self.bytes = bytes
        self.seconds = seconds
    }

    public var days: Int { max(1, Int((seconds / 86_400).rounded())) }
}
