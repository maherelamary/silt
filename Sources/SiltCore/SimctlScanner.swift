import Foundation

/// Reads iOS simulators and runtimes through `xcrun simctl`.
///
/// Everything here goes through the official tool rather than reading
/// CoreSimulator's folders directly. Touching those paths behind
/// CoreSimulatorService's back is how people corrupt their simulator set.
public struct SimctlScanner: Sendable {

    /// When true, every simulator's data folder is walked for an exact
    /// allocated size. Accurate but slow — a simulator holds a lot of small
    /// files. When false (the default) simctl's own `dataPathSize` is used.
    ///
    /// Note that this changes the *meaning* of the recorded size, not only its
    /// accuracy: `dataPathSize` is a logical size, a walk reports allocated
    /// size. History rows written either side of a change are not comparable,
    /// so growth for an item will read oddly for one scan after you flip it.
    public var preciseSizing: Bool

    public init(preciseSizing: Bool = false) {
        self.preciseSizing = preciseSizing
    }

    public func scan() -> [DiskItem] {
        let devices = scanDevices()
        let usedRuntimeIdentifiers = Set(devices.compactMap { $0.runtimeIdentifier })
        return devices.map { $0.item } + scanRuntimes(usedBy: usedRuntimeIdentifiers)
    }

    // MARK: - Devices

    private struct ScannedDevice {
        let item: DiskItem
        let runtimeIdentifier: String?
    }

    private func scanDevices() -> [ScannedDevice] {
        guard let root = json(["simctl", "list", "devices", "--json"]),
              let byRuntime = root["devices"] as? [String: Any] else { return [] }

        var results: [ScannedDevice] = []
        var seen = Set<FileKey>()

        for (runtimeIdentifier, value) in byRuntime {
            guard let devices = value as? [[String: Any]] else { continue }
            let runtimeName = Self.prettyRuntimeName(runtimeIdentifier)

            for device in devices {
                guard let udid = device["udid"] as? String,
                      let name = device["name"] as? String else { continue }

                let dataPath = device["dataPath"] as? String
                let state = device["state"] as? String ?? "Shutdown"
                let isAvailable = device["isAvailable"] as? Bool ?? true

                var dataBytes: Int64 = 0
                if preciseSizing, let dataPath {
                    dataBytes = DiskUsage.treeSize(atPath: dataPath, seen: &seen)
                } else if let reported = device["dataPathSize"] as? NSNumber {
                    dataBytes = reported.int64Value
                } else if let dataPath {
                    dataBytes = DiskUsage.treeSize(atPath: dataPath, seen: &seen)
                }

                // Device logs live outside the data path and nothing cleans
                // them up. `simctl erase` does not touch them either, which is
                // why they are tracked apart from the erasable portion.
                var logBytes: Int64 = 0
                if let reported = device["logPathSize"] as? NSNumber {
                    logBytes = reported.int64Value
                } else if let logPath = device["logPath"] as? String {
                    logBytes = DiskUsage.treeSize(atPath: logPath, seen: &seen)
                }

                let item = DiskItem(
                    id: "sim:" + udid,
                    name: name,
                    detail: isAvailable ? runtimeName : "Runtime removed",
                    platform: .ios,
                    kind: .simulator,
                    path: dataPath ?? "",
                    bytes: dataBytes + logBytes,
                    logBytes: logBytes,
                    isRunning: state == "Booted",
                    isOrphan: !isAvailable,
                    orphanReason: isAvailable ? nil : "Its runtime is no longer installed"
                )
                results.append(ScannedDevice(item: item, runtimeIdentifier: isAvailable ? runtimeIdentifier : nil))
            }
        }
        return results
    }

    // MARK: - Runtimes

    private func scanRuntimes(usedBy used: Set<String>) -> [DiskItem] {
        guard let root = runtimeList() else { return [] }

        var items: [DiskItem] = []
        var seen = Set<FileKey>()

        for (key, value) in root {
            guard let runtime = value as? [String: Any] else { continue }

            let runtimeIdentifier = runtime["runtimeIdentifier"] as? String
            let version = runtime["version"] as? String ?? key
            let path = runtime["path"] as? String ?? ""

            var bytes: Int64 = 0
            if let reported = runtime["sizeBytes"] as? NSNumber {
                bytes = reported.int64Value
            } else if !path.isEmpty {
                bytes = DiskUsage.treeSize(atPath: path, seen: &seen)
            }

            let platformName = Self.platformName(runtime["platformIdentifier"] as? String)
            let isOrphan = runtimeIdentifier.map { !used.contains($0) } ?? false

            // `simctl runtime delete` accepts the top-level key whether it is
            // a build string or an image UUID, so it is safe as the handle.
            items.append(DiskItem(
                id: "runtime:" + key,
                name: "\(platformName) \(version) runtime",
                detail: isOrphan ? "No devices use this" : "In use",
                platform: .ios,
                kind: .runtime,
                path: path,
                bytes: bytes,
                isRunning: false,
                isOrphan: isOrphan,
                orphanReason: isOrphan ? "No simulator device is built on it" : nil
            ))
        }
        return items
    }

    /// Older Xcode releases only accept the short flag. Falling back keeps
    /// runtimes from silently disappearing from the panel.
    private func runtimeList() -> [String: Any]? {
        json(["simctl", "runtime", "list", "--json"]) ?? json(["simctl", "runtime", "list", "-j"])
    }

    // MARK: - Helpers

    private func json(_ arguments: [String]) -> [String: Any]? {
        guard let result = try? Shell.run("/usr/bin/xcrun", arguments), result.ok,
              let data = result.stdout.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-4" -> "iOS 18.4"
    static func prettyRuntimeName(_ identifier: String) -> String {
        let tail = identifier.components(separatedBy: ".").last ?? identifier
        let parts = tail.components(separatedBy: "-")
        guard let platform = parts.first, parts.count > 1 else { return tail }
        return platform + " " + parts.dropFirst().joined(separator: ".")
    }

    /// "com.apple.platform.iphonesimulator" -> "iOS"
    static func platformName(_ identifier: String?) -> String {
        switch identifier {
        case .some(let value) where value.contains("iphone"): return "iOS"
        case .some(let value) where value.contains("appletv"): return "tvOS"
        case .some(let value) where value.contains("watch"): return "watchOS"
        case .some(let value) where value.contains("xr"): return "visionOS"
        default: return "iOS"
        }
    }
}
