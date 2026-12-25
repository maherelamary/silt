import Foundation

/// Stopping a running simulator or emulator so an action can proceed.
///
/// Both platforms are asked to shut down properly rather than killed. An
/// emulator's qcow2 image half-written by a SIGKILL is exactly the kind of
/// corruption this app exists to avoid causing, so nothing here sends a signal
/// to a process.
public enum DeviceControl {

    public static func canStop(_ item: DiskItem) -> Bool {
        item.isRunning && (item.kind == .simulator || item.kind == .emulator)
    }

    /// Returns once the device is down, so a scan straight afterwards does not
    /// find it still running.
    ///
    /// Has the same safety gate as `Actions.perform`. Stopping a device destroys
    /// nothing, but "dry run" is only a useful promise if it is unconditional.
    @discardableResult
    public static func stop(
        _ item: DiskItem, dryRun: Bool = true, simctl: SimctlScanner = SimctlScanner()
    ) throws -> String {
        switch item.kind {
        case .simulator: return try stopSimulator(item, dryRun: dryRun, simctl: simctl)
        case .emulator:  return try stopEmulator(item, dryRun: dryRun)
        default:
            throw ActionError.commandFailed("There is nothing to stop for \(item.name).")
        }
    }

    /// The same items with one platform's devices listed afresh.
    ///
    /// A scan can be minutes old by the time someone confirms an action, and a
    /// device started in between is exactly the one that must not be touched.
    /// It may not even have existed when the scan ran, so the devices are
    /// listed again rather than looked up one by one. No answer means nothing
    /// may be touched, so this throws instead of trusting the old state. When
    /// a device does not say what it runs on, the usage of every runtime or
    /// system image is unknown again.
    public static func refreshed(
        _ items: [DiskItem],
        for platform: Platform,
        simctl: SimctlScanner = SimctlScanner(),
        android: AndroidScanner = AndroidScanner()
    ) throws -> [DiskItem] {
        let found = platform == .ios ? simctl.currentDevices() : android.currentDevices()
        guard let found else {
            throw ActionError.cannotCheck(platform == .ios ? "simulators" : "emulators")
        }
        let isUsageKnown = found.unreadIDs.isEmpty && found.items.allSatisfy(\.isBaseKnown)
        let others = items.filter { $0.isBase || $0.platform != platform }.map {
            $0.platform == platform && !isUsageKnown ? $0.withUnknownUsage() : $0
        }
        return others + found.items
    }

    /// The shutdown command as text, without looking anything up.
    static func stopDescription(_ item: DiskItem) -> String {
        item.kind == .emulator
            ? "adb -s \(ActionEffect.quoted("<\(item.name)>")) emu kill"
            : "/usr/bin/xcrun simctl shutdown " + item.id.dropFirst("sim:".count)
    }

    // MARK: - iOS

    private static func stopSimulator(_ item: DiskItem, dryRun: Bool, simctl: SimctlScanner) throws -> String {
        let udid = String(item.id.dropFirst("sim:".count))
        let arguments = ["simctl", "shutdown", udid]

        if dryRun {
            return "DRY RUN: /usr/bin/xcrun " + arguments.joined(separator: " ")
        }

        let result = try Shell.run(simctl.xcrun, arguments, limit: .leave(after: 120))
        guard result.ok else {
            // simctl calls it an error when there is nothing left to shut down.
            let now = simctl.currentDevices()?.items.first { $0.id == item.id }
            if now?.isRunning == false { return "\(item.name) was already shut down" }
            throw ActionError.commandFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        return "Shut down \(item.name)"
    }

    // MARK: - Android

    static func stopEmulator(_ item: DiskItem, dryRun: Bool, adb: String? = adbPath()) throws -> String {
        let name = String(item.id.dropFirst("avd:".count))

        // It may have been closed since the scan, and adb would not see it.
        if AndroidScanner.isInUse(folder: item.path) == false { return "\(item.name) was already shut down" }

        guard let adb else {
            throw ActionError.commandFailed(
                "Could not find adb. Looked in the Android SDK and the usual Homebrew paths."
            )
        }
        guard let serial = try serial(ofEmulatorNamed: name, adb: adb) else {
            throw ActionError.commandFailed(
                "adb does not see \(item.name), so Silt cannot quit it. Close it in its own window, then try again."
            )
        }

        if dryRun {
            return "DRY RUN: \(adb) -s \(serial) emu kill"
        }

        let result = try Shell.run(adb, ["-s", serial, "emu", "kill"], limit: .leave(after: 30))
        guard result.ok else {
            throw ActionError.commandFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        // adb answers right away. The emulator then still has to save its
        // state, which can take a while.
        return waitUntilUnused(folder: item.path, timeout: 30)
            ? "Shut down \(item.name)"
            : "Asked \(item.name) to shut down. It is still closing, so scan again in a moment."
    }

    /// False when something still has files in the folder open after `timeout`.
    static func waitUntilUnused(folder: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while AndroidScanner.isInUse(folder: folder) != false {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return true
    }

    /// `adb devices` lists serials like `emulator-5554`; asking each one for
    /// its AVD name is the only reliable way to tell which is which. One that
    /// is frozen does not answer, which is no reason to give up on the others.
    static func serial(ofEmulatorNamed name: String, adb: String, patience: TimeInterval = 10) throws -> String? {
        // adb may have to start its server first.
        let listing = try Shell.run(adb, ["devices"], limit: .stop(after: 30))
        guard listing.ok else { return nil }

        for line in listing.stdout.components(separatedBy: .newlines) {
            let columns = line.components(separatedBy: "\t")
            guard columns.count >= 2,
                  columns[0].hasPrefix("emulator-"),
                  columns[1].trimmingCharacters(in: .whitespaces) == "device" else { continue }

            let candidate = columns[0]
            guard let answer = try? Shell.run(
                adb, ["-s", candidate, "emu", "avd", "name"], limit: .stop(after: patience)
            ) else { continue }
            // The reply is the name, then a line reading "OK".
            let reported = answer.stdout
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && $0 != "OK" }

            if reported == name { return candidate }
        }
        return nil
    }

    /// A GUI app launched from Finder inherits none of the shell's environment,
    /// so ANDROID_SDK_ROOT is usually absent and the default location matters.
    private static func adbPath() -> String? {
        let environment = ProcessInfo.processInfo.environment
        let roots = [
            environment["ANDROID_SDK_ROOT"],
            environment["ANDROID_HOME"],
            (NSHomeDirectory() as NSString).appendingPathComponent("Library/Android/sdk"),
        ].compactMap { $0 }

        let candidates = roots.map { ($0 as NSString).appendingPathComponent("platform-tools/adb") }
            + ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", "/usr/bin/adb"]

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
