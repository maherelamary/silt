import Foundation

/// Reads iOS simulators and runtimes through `xcrun simctl`.
///
/// Everything here goes through the official tool rather than reading
/// CoreSimulator's folders directly. Touching those paths behind
/// CoreSimulatorService's back is how people corrupt their simulator set.
public struct SimctlScanner: Sendable {

    /// Replaced in tests, to see what happens when simctl fails.
    var xcrun = "/usr/bin/xcrun"
    /// It answers in under a second, but can take a while after a restart.
    var patience: TimeInterval = 60
    var devicesFolder = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Developer/CoreSimulator/Devices")

    public init() {}

    public func scan() -> ScanResult {
        let runtimes = runtimeList()
        let installed = runtimes.map { list in
            Set(list.values.compactMap { ($0 as? [String: Any])?["runtimeIdentifier"] as? String })
        }
        let devices = scanDevices(installedRuntimes: installed).map(measured)

        // Without Xcode there is no simctl to ask. That is only a failure when
        // there are simulators on disk it should have told us about.
        if devices == nil, runtimes == nil, !FileManager.default.fileExists(atPath: devicesFolder) {
            return ScanResult()
        }

        var result = ScanResult(items: devices ?? [])
        if devices == nil { result.unread.insert(.simulator) }
        if let runtimes {
            result.items += scanRuntimes(runtimes, usedBy: devices.map { Set($0.compactMap(\.baseKey)) })
        } else {
            result.unread.insert(.runtime)
        }
        return result
    }

    /// Every simulator as it is right now, without going through their data.
    /// nil when simctl could not answer.
    func currentDevices() -> ScanResult? {
        scanDevices(installedRuntimes: nil).map { ScanResult(items: $0) }
    }

    /// "Booting" and "Shutting Down" count: the data is in use in both.
    static func isRunning(state: String?) -> Bool {
        guard let state else { return false }
        return state != "Shutdown" && state != "Creating"
    }

    // MARK: - Devices

    /// The same simulators with the size of what is really in their folders.
    /// simctl leaves compressed files out of its number, about 300 MB of system
    /// data in a simulator that has been used. That number stays when a folder
    /// cannot be read, and is what the history goes on with.
    private func measured(_ devices: [DiskItem]) -> [DiskItem] {
        zip(devices, DiskUsage.treeSizes(atPaths: devices.map(\.path))).map { device, dataBytes in
            guard dataBytes > 0 else { return device }
            var device = device
            let reported = device.bytes
            device.bytes = dataBytes + device.logBytes
            // Without a number from simctl there is none to go on with.
            if reported > device.logBytes { device.notInHistory = device.bytes - reported }
            return device
        }
    }

    /// Every simulator with the size simctl gives. nil when simctl could not
    /// answer, which is not the same as none.
    private func scanDevices(installedRuntimes: Set<String>?) -> [DiskItem]? {
        guard let root = json(["simctl", "list", "devices", "--json"]),
              let byRuntime = root["devices"] as? [String: Any] else { return nil }

        var results: [DiskItem] = []

        for (runtimeIdentifier, value) in byRuntime {
            guard let devices = value as? [[String: Any]] else { continue }
            let runtimeName = Self.prettyRuntimeName(runtimeIdentifier)

            for device in devices {
                guard let udid = device["udid"] as? String,
                      let name = device["name"] as? String else { continue }

                let dataPath = device["dataPath"] as? String
                let isAvailable = device["isAvailable"] as? Bool ?? true

                // "Unavailable" also covers a runtime the selected Xcode or
                // this macOS cannot run. Only one that is really gone makes
                // the simulator useless.
                let lostItsRuntime = !isAvailable
                    && installedRuntimes.map { !$0.contains(runtimeIdentifier) } ?? false
                let detail: String
                if lostItsRuntime {
                    detail = "Runtime removed"
                } else if isAvailable {
                    detail = runtimeName
                } else {
                    let reason = (device["availabilityError"] as? String).map { ": " + $0 } ?? ""
                    detail = runtimeName + ", unavailable" + reason
                }

                let dataBytes = (device["dataPathSize"] as? NSNumber)?.int64Value ?? 0

                // Device logs live outside the data path and nothing cleans
                // them up. `simctl erase` and `simctl delete` do not touch them
                // either, which is why they are tracked apart from the rest.
                var logBytes: Int64 = 0
                if let reported = device["logPathSize"] as? NSNumber {
                    logBytes = reported.int64Value
                } else if let logPath = device["logPath"] as? String {
                    logBytes = DiskUsage.treeSize(atPath: logPath)
                }

                results.append(DiskItem(
                    id: "sim:" + udid,
                    name: name,
                    detail: detail,
                    platform: .ios,
                    kind: .simulator,
                    path: dataPath ?? "",
                    bytes: dataBytes + logBytes,
                    logBytes: logBytes,
                    isRunning: Self.isRunning(state: device["state"] as? String),
                    isOrphan: lostItsRuntime,
                    orphanReason: lostItsRuntime ? "Its runtime is no longer installed" : nil,
                    baseKey: runtimeIdentifier,
                    lastUsed: Self.date(device["lastUsedAt"]),
                    form: Self.form(ofDeviceType: device["deviceTypeIdentifier"] as? String ?? name)
                ))
            }
        }
        return results
    }

    // MARK: - Runtimes

    /// `used` is nil when the simulators could not be listed. No runtime is
    /// called unused then.
    private func scanRuntimes(_ root: [String: Any], usedBy used: Set<String>?) -> [DiskItem] {
        let names = runtimeNames(root)
        var items: [DiskItem] = []
        var seen = Set<FileKey>()

        for (key, value) in root {
            guard let runtime = value as? [String: Any] else { continue }

            let runtimeIdentifier = runtime["runtimeIdentifier"] as? String
            let path = runtime["path"] as? String ?? ""

            var bytes: Int64 = 0
            if let reported = runtime["sizeBytes"] as? NSNumber {
                bytes = reported.int64Value
            } else if !path.isEmpty {
                bytes = DiskUsage.treeSize(atPath: path, seen: &seen)
            }

            let build = runtime["build"] as? String
            let state = runtime["state"] as? String
            let notReady = state.flatMap { $0 == "Ready" ? nil : $0.lowercased() }
            let isOrphan = runtimeIdentifier.flatMap { key in used.map { !$0.contains(key) } } ?? false

            // `simctl runtime delete` accepts the top-level key whether it is
            // a build string or an image UUID, so it is safe as the handle.
            items.append(DiskItem(
                id: "runtime:" + key,
                name: names[key] ?? key,
                detail: ["Runtime", build.map { "build " + $0 }, notReady].compactMap { $0 }.joined(separator: ", "),
                platform: .ios,
                kind: .runtime,
                path: path,
                bytes: bytes,
                isRunning: false,
                isOrphan: isOrphan,
                orphanReason: isOrphan ? "No simulator uses it" : nil,
                baseKey: runtimeIdentifier,
                build: build,
                state: state,
                isDeletable: runtime["deletable"] as? Bool ?? true,
                isUsageKnown: used != nil,
                addedAt: DiskUsage.created(atPath: path),
                lastUsed: Self.date(runtime["lastUsedAt"])
            ))
        }
        return items
    }

    /// Older Xcode releases only accept the short flag. Falling back keeps
    /// runtimes from silently disappearing from the panel. One that does not
    /// answer at all will not answer to the other flag either.
    private func runtimeList() -> [String: Any]? {
        do {
            return try answer(["simctl", "runtime", "list", "--json"]) ?? answer(["simctl", "runtime", "list", "-j"])
        } catch {
            return nil
        }
    }

    /// Apple ships some runtimes for a single device, with the same version
    /// number as the general one. Without this the panel lists the same name
    /// twice and there is no telling which is which.
    private func runtimeNames(_ root: [String: Any]) -> [String: String] {
        var labels: [RuntimeLabel] = []
        for (key, value) in root {
            guard let runtime = value as? [String: Any] else { continue }
            let platform = Self.platformName(runtime["platformIdentifier"] as? String)
            labels.append(RuntimeLabel(
                key: key,
                version: platform + " " + (runtime["version"] as? String ?? key),
                build: runtime["build"] as? String,
                model: (runtime["runtimeIdentifier"] as? String).flatMap(Self.deviceModel(inRuntime:))
            ))
        }

        var modelNames: [String: String] = [:]
        if labels.contains(where: { $0.model != nil }),
           let types = json(["simctl", "list", "devicetypes", "--json"])?["devicetypes"] as? [[String: Any]] {
            for type in types {
                guard let model = type["modelIdentifier"] as? String,
                      let name = type["name"] as? String else { continue }
                modelNames[model] = name
            }
        }
        return Self.names(for: labels, modelNames: modelNames)
    }

    struct RuntimeLabel {
        let key: String
        let version: String
        let build: String?
        let model: String?
    }

    /// The version, then the device it is limited to, then the build if two
    /// would still read the same.
    static func names(for labels: [RuntimeLabel], modelNames: [String: String]) -> [String: String] {
        var names: [String: String] = [:]
        for label in labels {
            names[label.key] = label.model.map { "\(label.version) for \(modelNames[$0] ?? $0)" } ?? label.version
        }
        let counts = Dictionary(names.values.map { ($0, 1) }, uniquingKeysWith: +)
        for label in labels {
            guard let name = names[label.key], counts[name, default: 0] > 1, let build = label.build else { continue }
            names[label.key] = "\(name) (\(build))"
        }
        return names
    }

    // MARK: - Helpers

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    /// "com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4" -> tablet,
    /// "…iPhone-Duo" -> foldable
    static func form(ofDeviceType identifier: String) -> FormFactor {
        let tail = identifier.components(separatedBy: ".").last ?? identifier
        if tail.hasPrefix("iPad") { return .tablet }
        if tail.hasPrefix("iPhone-Duo") { return .foldable }
        if tail.contains("Watch") { return .watch }
        if tail.contains("TV") { return .tv }
        if tail.contains("Vision") { return .headset }
        return .phone
    }

    /// Splits "…SimRuntime.iOS-27-2-iPhone19-4" into the platform, the version
    /// numbers, and whatever follows them.
    private static func runtimeParts(_ identifier: String) -> (platform: String, version: [String], rest: [String])? {
        let tail = identifier.components(separatedBy: ".").last ?? identifier
        let parts = tail.components(separatedBy: "-")
        guard let platform = parts.first, parts.count > 1 else { return nil }
        let version = Array(parts.dropFirst().prefix { !$0.isEmpty && $0.allSatisfy(\.isNumber) })
        guard !version.isEmpty else { return nil }
        return (platform, version, Array(parts.dropFirst(1 + version.count)))
    }

    /// "…iOS-27-2-iPhone19-4" -> "iPhone19,4". nil for a general runtime.
    static func deviceModel(inRuntime identifier: String) -> String? {
        guard let rest = runtimeParts(identifier)?.rest, !rest.isEmpty else { return nil }
        return rest.joined(separator: ",")
    }

    private func json(_ arguments: [String]) -> [String: Any]? {
        (try? answer(arguments)) ?? nil
    }

    /// nil when simctl refused or made no sense. Throws when it did not answer.
    private func answer(_ arguments: [String]) throws -> [String: Any]? {
        let result = try Shell.run(xcrun, arguments, limit: .stop(after: patience))
        guard result.ok, let data = result.stdout.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-18-4" -> "iOS 18.4"
    static func prettyRuntimeName(_ identifier: String) -> String {
        guard let parts = runtimeParts(identifier) else {
            return identifier.components(separatedBy: ".").last ?? identifier
        }
        return parts.platform + " " + parts.version.joined(separator: ".")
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
