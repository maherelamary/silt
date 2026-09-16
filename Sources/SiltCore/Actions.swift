import Foundation

/// What an action costs to undo. This is the number the UI leads with — the
/// real currency here is rebuild minutes, not gigabytes.
public struct RestoreCost: Sendable {
    public let summary: String
    public let approximateMinutes: Int

    public init(summary: String, approximateMinutes: Int) {
        self.summary = summary
        self.approximateMinutes = approximateMinutes
    }
}

public enum ActionEffect: Sendable {
    case command(executable: String, arguments: [String])
    case removePaths([String])

    public var shellDescription: String {
        switch self {
        case .command(let executable, let arguments):
            return ([executable] + arguments).joined(separator: " ")
        case .removePaths(let paths):
            return "rm -rf " + paths.joined(separator: " ")
        }
    }
}

public struct CleanupAction: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let frees: Int64
    public let restore: RestoreCost
    public let effect: ActionEffect

    /// Styling only: whether the button should read as dangerous.
    public let isDestructive: Bool

    /// Whether the item itself stops existing afterwards. Distinct from
    /// `isDestructive` on purpose — erasing a simulator is destructive but the
    /// device remains, and the UI needs to know the difference to decide where
    /// to navigate once the action completes.
    public let removesItem: Bool

    public init(
        id: String,
        title: String,
        frees: Int64,
        restore: RestoreCost,
        effect: ActionEffect,
        isDestructive: Bool,
        removesItem: Bool
    ) {
        self.id = id
        self.title = title
        self.frees = frees
        self.restore = restore
        self.effect = effect
        self.isDestructive = isDestructive
        self.removesItem = removesItem
    }
}

public enum ActionError: Error, LocalizedError {
    case isRunning(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .isRunning(let name):
            return "\(name) is running. Quit it first."
        case .commandFailed(let message):
            return message
        }
    }
}

public enum Actions {

    /// SAFETY GATE.
    ///
    /// While this is true nothing is deleted — `perform` returns the exact
    /// command it would have run so you can read it first. Flip it to false
    /// only after going through every effect below.
    public static var dryRun = true

    public static func available(for item: DiskItem) -> [CleanupAction] {
        switch item.kind {
        case .simulator:
            let udid = identifier(item, prefix: "sim:")
            return [
                CleanupAction(
                    id: item.id + ":erase",
                    title: "Erase content and settings",
                    frees: max(0, item.bytes - item.logBytes),
                    restore: RestoreCost(summary: "Reinstall your app", approximateMinutes: 2),
                    effect: .command(executable: "/usr/bin/xcrun", arguments: ["simctl", "erase", udid]),
                    isDestructive: false,
                    removesItem: false
                ),
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the simulator",
                    frees: item.bytes,
                    restore: RestoreCost(summary: "Recreate the device, the runtime is kept", approximateMinutes: 1),
                    effect: .command(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", udid]),
                    isDestructive: true,
                    removesItem: true
                ),
            ]

        case .runtime:
            return [
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the runtime",
                    frees: item.bytes,
                    restore: RestoreCost(summary: "Multi-gigabyte download from Apple", approximateMinutes: 8),
                    effect: .command(
                        executable: "/usr/bin/xcrun",
                        arguments: ["simctl", "runtime", "delete", identifier(item, prefix: "runtime:")]
                    ),
                    isDestructive: true,
                    removesItem: true
                )
            ]

        case .emulator:
            let snapshots = (item.path as NSString).appendingPathComponent("snapshots")
            return [
                CleanupAction(
                    id: item.id + ":snapshots",
                    title: "Delete snapshots",
                    frees: DiskUsage.treeSize(atPath: snapshots),
                    restore: RestoreCost(summary: "Next launch is a cold boot", approximateMinutes: 1),
                    effect: .removePaths([snapshots]),
                    isDestructive: false,
                    removesItem: false
                ),
                CleanupAction(
                    id: item.id + ":wipe",
                    title: "Wipe data",
                    frees: userDataSize(item),
                    restore: RestoreCost(summary: "Reinstall your app", approximateMinutes: 2),
                    effect: .removePaths(userDataPaths(item)),
                    isDestructive: false,
                    removesItem: false
                ),
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the emulator",
                    frees: item.bytes,
                    restore: RestoreCost(summary: "Recreate the AVD", approximateMinutes: 5),
                    effect: .removePaths([item.path, configPath(item)]),
                    isDestructive: true,
                    removesItem: true
                ),
            ]

        case .systemImage:
            return [
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the system image",
                    frees: item.bytes,
                    restore: RestoreCost(summary: "Re-download through sdkmanager", approximateMinutes: 5),
                    effect: .removePaths([item.path]),
                    isDestructive: true,
                    removesItem: true
                )
            ]
        }
    }

    /// Runs an action, or describes it while `dryRun` is on.
    ///
    /// Two guards stand in front of every effect: the item must not be
    /// running, and a runtime is never removed out from under a live Xcode.
    @discardableResult
    public static func perform(_ action: CleanupAction, on item: DiskItem) throws -> String {
        guard !item.isRunning else { throw ActionError.isRunning(item.name) }

        if item.kind == .runtime, Shell.isProcessRunning("Xcode") {
            throw ActionError.isRunning("Xcode")
        }

        let description = action.effect.shellDescription
        if dryRun { return "DRY RUN: " + description }

        switch action.effect {
        case .command(let executable, let arguments):
            let result = try Shell.run(executable, arguments)
            guard result.ok else {
                let message = result.stderr.isEmpty ? result.stdout : result.stderr
                throw ActionError.commandFailed(message)
            }
        case .removePaths(let paths):
            for path in paths where FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        }
        return description
    }

    // MARK: - Helpers

    private static func identifier(_ item: DiskItem, prefix: String) -> String {
        item.id.hasPrefix(prefix) ? String(item.id.dropFirst(prefix.count)) : item.id
    }

    /// `<avdHome>/Pixel_7.avd` is paired with `<avdHome>/Pixel_7.ini`.
    private static func configPath(_ item: DiskItem) -> String {
        let directory = (item.path as NSString).deletingLastPathComponent
        let name = identifier(item, prefix: "avd:")
        return (directory as NSString).appendingPathComponent(name + ".ini")
    }

    private static func userDataPaths(_ item: DiskItem) -> [String] {
        ["userdata-qemu.img", "userdata-qemu.img.qcow2", "userdata.img", "userdata.img.qcow2", "cache.img"]
            .map { (item.path as NSString).appendingPathComponent($0) }
    }

    private static func userDataSize(_ item: DiskItem) -> Int64 {
        var seen = Set<FileKey>()
        var total: Int64 = 0
        for path in userDataPaths(item) {
            total += DiskUsage.treeSize(atPath: path, seen: &seen)
        }
        return total
    }
}
