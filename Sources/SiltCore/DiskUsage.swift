import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Identifies a file on disk, so one with several hardlinks is counted once.
/// APFS clones are not caught by this: each has an inode of its own.
public struct FileKey: Hashable, Sendable {
    public let device: Int64
    public let inode: UInt64
}

public enum DiskUsage {

    /// Allocated size in bytes, from `st_blocks * 512`.
    ///
    /// Logical size lies badly for the two biggest files we track:
    /// `userdata-qemu.img.qcow2` and the simulator runtime disk images are
    /// sparse. An APFS clone still reports its full size here, although
    /// deleting it only gives back what it does not share. See `removal`.
    public static func allocated(atPath path: String) -> (bytes: Int64, key: FileKey)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let key = FileKey(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
        return (Int64(info.st_blocks) * 512, key)
    }

    /// Total allocated size of a file or directory tree, deduplicating any file
    /// reached more than once. Pass a shared `seen` set across several trees so
    /// a hardlink that is in two of them is not double counted.
    public static func treeSize(atPath root: String, seen: inout Set<FileKey>) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) else { return 0 }

        if !isDirectory.boolValue {
            guard let entry = allocated(atPath: root) else { return 0 }
            return seen.insert(entry.key).inserted ? entry.bytes : 0
        }

        var total: Int64 = 0
        forEachEntry(in: root) { path in
            guard let entry = allocated(atPath: path), seen.insert(entry.key).inserted else { return }
            total += entry.bytes
        }
        return total
    }

    /// The path itself and everything below it.
    private static func forEachEntry(in root: String, _ visit: (String) -> Void) {
        visit(root)
        let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: root),
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, _ in true }
        )
        guard let enumerator else { return }
        for case let url as URL in enumerator { visit(url.path) }
    }

    public static func treeSize(atPath root: String) -> Int64 {
        var seen = Set<FileKey>()
        return treeSize(atPath: root, seen: &seen)
    }

    /// Each tree on its own, several at a time.
    static func treeSizes(atPaths roots: [String]) -> [Int64] {
        let sizes = Sizes(count: roots.count)
        DispatchQueue.concurrentPerform(iterations: roots.count) { sizes.set($0, treeSize(atPath: roots[$0])) }
        return sizes.all
    }

    private final class Sizes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int64]
        init(count: Int) { values = Array(repeating: 0, count: count) }
        func set(_ index: Int, _ value: Int64) { lock.lock(); values[index] = value; lock.unlock() }
        var all: [Int64] { lock.lock(); defer { lock.unlock() }; return values }
    }

    /// What removing something gives back, and what it does not because files
    /// that stay behind use the same space.
    public struct Removal: Equatable, Sendable {
        public var frees: Int64 = 0
        public var staysShared: Int64 = 0
    }

    /// Measures what removing all of these together would give back. nil when
    /// none of them is there to measure.
    ///
    /// When in doubt the space counts as shared, also between two clones that
    /// both go: finding more room than was promised is better than less.
    public static func removal(of paths: [String]) -> Removal? {
        var result = Removal()
        var found = false
        // A file with several names is only gone when the last one is.
        var names: [FileKey: Int] = [:]

        for root in paths {
            var top = stat()
            guard lstat(root, &top) == 0 else { continue }
            found = true
            // Removing a link leaves alone what it leads to.
            guard top.st_mode & S_IFMT != S_IFLNK else { continue }

            forEachEntry(in: root) { path in
                var info = stat()
                guard lstat(path, &info) == 0 else { return }
                let bytes = Int64(info.st_blocks) * 512
                guard info.st_mode & S_IFMT == S_IFREG else { result.frees += bytes; return }

                if info.st_nlink > 1 {
                    let key = FileKey(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
                    names[key, default: 0] += 1
                    if names[key] == 1 { result.staysShared += bytes }
                    guard names[key] == Int(info.st_nlink) else { return }
                    result.staysShared -= bytes
                }
                let own = min(bytes, ownBytes(atPath: path) ?? bytes)
                result.frees += own
                result.staysShared += bytes - own
            }
        }
        return found ? result : nil
    }

    /// The part of a file that no APFS clone of it uses as well. nil when it
    /// has no clones, or is on a disk that does not have them.
    ///
    /// The flag has to be asked first. A compressed file always claims to have
    /// nothing of its own, although nothing else may hold on to it.
    private static func ownBytes(atPath path: String) -> Int64? {
        guard let flags = attribute(ATTR_CMNEXT_EXT_FLAGS, atPath: path),
              flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0,
              let own = attribute(ATTR_CMNEXT_PRIVATESIZE, atPath: path)
        else { return nil }
        return max(0, Int64(bitPattern: own))
    }

    /// One of the 64-bit values `getattrlist` has beyond what `stat` tells.
    private static func attribute(_ name: Int32, atPath path: String) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.forkattr = UInt32(name)
        // The length of the answer, then the value, with nothing in between.
        var answer: (UInt32, UInt32, UInt32) = (0, 0, 0)
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
        guard getattrlist(path, &request, &answer, 12, options) == 0, answer.0 == 12 else { return nil }
        return UInt64(answer.1) | UInt64(answer.2) << 32
    }

    /// When a file or folder was created on this disk.
    static func created(atPath path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
    }

    static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    /// Room left on the disk that holds this path.
    public static func free(atPath path: String) -> Int64? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// What is taking the space inside a device, largest first, in words a
    /// person would use. The folders behind each line are kept in `note`.
    public static func breakdown(of item: DiskItem) -> [DiskEntry] {
        guard !item.isBase, !item.path.isEmpty else { return [] }
        let entries = grouped(children(atPath: item.path), kind: item.kind)
        guard item.logBytes >= 1_000_000 else { return entries }
        // Part of the size, but kept in another folder.
        return (entries + [DiskEntry(id: "Logs", name: "Logs", bytes: item.logBytes)]).sorted { $0.bytes > $1.bytes }
    }

    static func grouped(_ children: [DiskEntry], kind: ItemKind) -> [DiskEntry] {
        Dictionary(grouping: children) { label(for: $0.name, kind: kind) }
            .map { label, entries in
                DiskEntry(
                    id: label,
                    name: label,
                    bytes: entries.reduce(0) { $0 + $1.bytes },
                    note: entries.map(\.name).joined(separator: ", ")
                )
            }
            .filter { $0.bytes >= 1_000_000 }
            .sorted { $0.bytes > $1.bytes }
    }

    static func label(for name: String, kind: ItemKind) -> String {
        if kind == .emulator {
            if name.hasPrefix("userdata") { return "Apps and data" }
            if name.hasPrefix("sdcard") { return "SD card" }
            if name.hasPrefix("snapshots") { return "Snapshots" }
            if name.hasPrefix("cache") { return "Cache" }
            return "Emulator files"
        }
        switch name {
        case "Containers": return "Installed apps and their data"
        case "Media": return "Photos and media"
        case "Documents", "Downloads": return "Documents and downloads"
        case "tmp": return "Temporary files"
        default: return "System data"
        }
    }

    /// The immediate children of a folder, largest first.
    static func children(atPath root: String) -> [DiskEntry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }

        var seen = Set<FileKey>()
        var entries: [DiskEntry] = []
        for name in names.sorted() {
            let path = (root as NSString).appendingPathComponent(name)
            let bytes = treeSize(atPath: path, seen: &seen)
            guard bytes > 0 else { continue }
            entries.append(DiskEntry(id: path, name: name, bytes: bytes))
        }
        return entries.sorted { $0.bytes > $1.bytes }
    }
}

public struct DiskEntry: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let note: String?

    public init(id: String, name: String, bytes: Int64, note: String? = nil) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.note = note
    }
}
