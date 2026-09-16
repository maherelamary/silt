import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Identifies a physical file so hardlinks and APFS clones are counted once.
public struct FileKey: Hashable, Sendable {
    public let device: Int64
    public let inode: UInt64
}

public enum DiskUsage {

    /// Allocated size in bytes, from `st_blocks * 512`.
    ///
    /// This is the number that matters here. Logical size lies badly for the
    /// two biggest files we track - `userdata-qemu.img.qcow2` and the simulator
    /// runtime disk images are sparse, and DerivedData and CoreSimulator lean
    /// on APFS clonefile, so summing logical sizes over-reports what deleting
    /// would actually give back.
    public static func allocated(atPath path: String) -> (bytes: Int64, key: FileKey)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let key = FileKey(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
        return (Int64(info.st_blocks) * 512, key)
    }

    /// Total allocated size of a file or directory tree, deduplicating any file
    /// reached more than once. Pass a shared `seen` set across several trees so
    /// a clone shared between two simulators is not double counted.
    public static func treeSize(atPath root: String, seen: inout Set<FileKey>) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) else { return 0 }

        if !isDirectory.boolValue {
            guard let entry = allocated(atPath: root) else { return 0 }
            return seen.insert(entry.key).inserted ? entry.bytes : 0
        }

        var total: Int64 = 0
        if let entry = allocated(atPath: root), seen.insert(entry.key).inserted {
            total += entry.bytes
        }

        let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: root),
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, _ in true }
        )
        guard let enumerator else { return total }

        for case let url as URL in enumerator {
            guard let entry = allocated(atPath: url.path) else { continue }
            if seen.insert(entry.key).inserted {
                total += entry.bytes
            }
        }
        return total
    }

    public static func treeSize(atPath root: String) -> Int64 {
        var seen = Set<FileKey>()
        return treeSize(atPath: root, seen: &seen)
    }

    /// The immediate children of a folder, largest first. This is what answers
    /// "what is actually taking the space" on the detail screen — for an AVD it
    /// surfaces `userdata-qemu.img.qcow2` and `snapshots/` by name.
    public static func children(atPath root: String, limit: Int = 6) -> [DiskEntry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }

        var seen = Set<FileKey>()
        var entries: [DiskEntry] = []
        for name in names.sorted() {
            let path = (root as NSString).appendingPathComponent(name)
            let bytes = treeSize(atPath: path, seen: &seen)
            guard bytes > 0 else { continue }
            entries.append(DiskEntry(id: path, name: name, bytes: bytes))
        }
        return Array(entries.sorted { $0.bytes > $1.bytes }.prefix(limit))
    }
}

public struct DiskEntry: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let bytes: Int64

    public init(id: String, name: String, bytes: Int64) {
        self.id = id
        self.name = name
        self.bytes = bytes
    }
}
