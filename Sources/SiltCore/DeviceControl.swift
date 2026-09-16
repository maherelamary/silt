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

    /// Honours `Actions.dryRun` like everything else: while it is on you get
    /// the command back instead of the effect. Stopping a device destroys
    /// nothing, but "dry run" is only a useful promise if it is unconditional.
    @discardableResult
    public static func stop(_ item: DiskItem) throws -> String {
        switch item.kind {
        case .simulator: return try stopSimulator(item)
        case .emulator:  return try stopEmulator(item)
        default:
            throw ActionError.commandFailed("There is nothing to stop for \(item.name).")
        }
    }

    // MARK: - iOS

    private static func stopSimulator(_ item: DiskItem) throws -> String {
        let udid = String(item.id.dropFirst("sim:".count))
        let arguments = ["simctl", "shutdown", udid]

        if Actions.dryRun {
            return "DRY RUN: /usr/bin/xcrun " + arguments.joined(separator: " ")
        }

        let result = try Shell.run("/usr/bin/xcrun", arguments)
        guard result.ok else {
            throw ActionError.commandFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        return "Shut down \(item.name)"
    }

    // MARK: - Android

    private static func stopEmulator(_ item: DiskItem) throws -> String {
        let name = String(item.id.dropFirst("avd:".count))

        guard let adb = adbPath() else {
            throw ActionError.commandFailed(
                "Could not find adb. Looked in the Android SDK and the usual Homebrew paths."
            )
        }
        guard let serial = try serial(ofEmulatorNamed: name, adb: adb) else {
            throw ActionError.commandFailed(
                "\(name) is marked as running but adb does not see it. It may have crashed; "
                + "the lock files in its folder can be removed by hand."
            )
        }

        if Actions.dryRun {
            return "DRY RUN: \(adb) -s \(serial) emu kill"
        }

        let result = try Shell.run(adb, ["-s", serial, "emu", "kill"])
        guard result.ok else {
            throw ActionError.commandFailed(result.stderr.isEmpty ? result.stdout : result.stderr)
        }
        return "Asked \(name) to shut down"
    }

    /// `adb devices` lists serials like `emulator-5554`; asking each one for
    /// its AVD name is the only reliable way to tell which is which.
    private static func serial(ofEmulatorNamed name: String, adb: String) throws -> String? {
        let listing = try Shell.run(adb, ["devices"])
        guard listing.ok else { return nil }

        for line in listing.stdout.components(separatedBy: .newlines) {
            let columns = line.components(separatedBy: "\t")
            guard columns.count >= 2,
                  columns[0].hasPrefix("emulator-"),
                  columns[1].trimmingCharacters(in: .whitespaces) == "device" else { continue }

            let candidate = columns[0]
            let answer = try Shell.run(adb, ["-s", candidate, "emu", "avd", "name"])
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
