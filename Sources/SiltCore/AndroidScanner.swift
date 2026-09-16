import Foundation

/// Reads Android AVDs and SDK system images straight off disk.
///
/// Unlike CoreSimulator there is no daemon holding locks, and an AVD is a
/// handful of large image files, so sizes here are always allocated sizes.
public struct AndroidScanner: Sendable {

    public let avdHome: String
    public let sdkHome: String

    public init(avdHome: String? = nil, sdkHome: String? = nil) {
        let environment = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()

        self.avdHome = avdHome
            ?? environment["ANDROID_AVD_HOME"]
            ?? (home as NSString).appendingPathComponent(".android/avd")

        self.sdkHome = sdkHome
            ?? environment["ANDROID_SDK_ROOT"]
            ?? environment["ANDROID_HOME"]
            ?? (home as NSString).appendingPathComponent("Library/Android/sdk")
    }

    public func scan() -> [DiskItem] {
        // One `seen` set across every tree, so a file reached twice - a cloned
        // base image, a hardlink - is only counted once in the total.
        var seen = Set<FileKey>()
        let avds = scanAVDs(seen: &seen)
        let usedImages = Set(avds.compactMap { $0.systemImageRelativePath })
        return avds.map { $0.item } + scanSystemImages(usedBy: usedImages, seen: &seen)
    }

    // MARK: - AVDs

    private struct ScannedAVD {
        let item: DiskItem
        let systemImageRelativePath: String?
    }

    private func scanAVDs(seen: inout Set<FileKey>) -> [ScannedAVD] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(atPath: avdHome) else { return [] }

        var results: [ScannedAVD] = []
        for entry in entries.sorted() where entry.hasSuffix(".avd") {
            let avdPath = (avdHome as NSString).appendingPathComponent(entry)
            let name = String(entry.dropLast(4))
            let config = Self.readIni(at: (avdPath as NSString).appendingPathComponent("config.ini"))

            let api = config["image.androidVersion.api"]
            let abi = config["abi.type"]
            let sysdir = config["image.sysdir.1"].map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            }

            var detailParts: [String] = []
            if let api { detailParts.append("API \(api)") }
            if let abi { detailParts.append(abi) }

            let item = DiskItem(
                id: "avd:" + name,
                name: name,
                detail: detailParts.isEmpty ? "Android emulator" : detailParts.joined(separator: " · "),
                platform: .android,
                kind: .emulator,
                path: avdPath,
                bytes: DiskUsage.treeSize(atPath: avdPath, seen: &seen),
                isRunning: Self.isRunning(avdPath: avdPath, name: name)
            )
            results.append(ScannedAVD(item: item, systemImageRelativePath: sysdir))
        }
        return results
    }

    /// The emulator drops lock entries while an AVD is booted, but leaves them
    /// behind when it crashes or is force quit. A stale lock would pin an AVD
    /// as "running" forever and block every action on it, so the lock is only
    /// believed when no process check contradicts it.
    static func isRunning(avdPath: String, name: String) -> Bool {
        let fileManager = FileManager.default
        let locked = ["hardware-qemu.ini.lock", "multiinstance.lock"].contains {
            fileManager.fileExists(atPath: (avdPath as NSString).appendingPathComponent($0))
        }
        guard locked else { return false }

        // nil means pgrep could not answer - keep trusting the lock.
        switch Shell.processMatchingCommandLine("avd " + name) {
        case .some(false): return false
        default: return true
        }
    }

    // MARK: - System images

    private func scanSystemImages(usedBy used: Set<String>, seen: inout Set<FileKey>) -> [DiskItem] {
        let fileManager = FileManager.default
        let root = (sdkHome as NSString).appendingPathComponent("system-images")
        guard let apiLevels = try? fileManager.contentsOfDirectory(atPath: root) else { return [] }

        var items: [DiskItem] = []
        for apiLevel in apiLevels.sorted() where !apiLevel.hasPrefix(".") {
            let apiPath = (root as NSString).appendingPathComponent(apiLevel)
            guard let tags = try? fileManager.contentsOfDirectory(atPath: apiPath) else { continue }

            for tag in tags.sorted() where !tag.hasPrefix(".") {
                let tagPath = (apiPath as NSString).appendingPathComponent(tag)
                guard let abis = try? fileManager.contentsOfDirectory(atPath: tagPath) else { continue }

                for abi in abis.sorted() where !abi.hasPrefix(".") {
                    let imagePath = (tagPath as NSString).appendingPathComponent(abi)
                    var isDirectory: ObjCBool = false
                    guard fileManager.fileExists(atPath: imagePath, isDirectory: &isDirectory),
                          isDirectory.boolValue else { continue }

                    let relative = "system-images/\(apiLevel)/\(tag)/\(abi)"
                    let isOrphan = !used.contains(relative)

                    items.append(DiskItem(
                        id: "sysimg:" + relative,
                        name: "\(apiLevel) · \(tag)",
                        detail: isOrphan ? "No AVD uses this" : "\(abi) · in use",
                        platform: .android,
                        kind: .systemImage,
                        path: imagePath,
                        bytes: DiskUsage.treeSize(atPath: imagePath, seen: &seen),
                        isRunning: false,
                        isOrphan: isOrphan,
                        orphanReason: isOrphan ? "No AVD is built on it" : nil
                    ))
                }
            }
        }
        return items
    }

    // MARK: - Helpers

    /// Minimal key=value reader for config.ini. Blank lines and # comments skipped.
    static func readIni(at path: String) -> [String: String] {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var values: [String: String] = [:]
        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        return values
    }
}
