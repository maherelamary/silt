import Foundation

public enum Platform: String, Codable, Sendable {
    case ios
    case android
}

public enum ItemKind: String, Codable, Sendable {
    case simulator      // an iOS simulator device
    case emulator       // an Android AVD
    case runtime        // an iOS simulator runtime
    case systemImage    // an Android system image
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
    /// Tracked separately because erasing a simulator does not remove them,
    /// so an "erase frees N" claim must subtract this.
    public var logBytes: Int64

    public var isRunning: Bool
    public var isOrphan: Bool
    public var orphanReason: String?

    public init(
        id: String,
        name: String,
        detail: String,
        platform: Platform,
        kind: ItemKind,
        path: String,
        bytes: Int64,
        logBytes: Int64 = 0,
        isRunning: Bool = false,
        isOrphan: Bool = false,
        orphanReason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.platform = platform
        self.kind = kind
        self.path = path
        self.bytes = bytes
        self.logBytes = logBytes
        self.isRunning = isRunning
        self.isOrphan = isOrphan
        self.orphanReason = orphanReason
    }
}

/// One scan, stored so growth can be computed later. This is the whole data
/// model behind "grew 6.2 GB in nine days".
public struct Snapshot: Codable, Sendable {
    public let takenAt: Date
    public let sizes: [String: Int64]

    public init(takenAt: Date, sizes: [String: Int64]) {
        self.takenAt = takenAt
        self.sizes = sizes
    }
}
