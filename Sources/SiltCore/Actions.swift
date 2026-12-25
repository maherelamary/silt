import Foundation

/// What it takes to carry on after an action. This is the number the UI leads
/// with — the real currency here is rebuild minutes, not gigabytes.
public struct RestoreCost: Sendable {
    public let summary: String
    public let approximateMinutes: Int

    /// What no amount of time brings back, as a sentence. nil for a download,
    /// which comes back exactly as it was.
    public let loss: String?

    public init(summary: String, approximateMinutes: Int, loss: String? = nil) {
        self.summary = summary
        self.approximateMinutes = approximateMinutes
        self.loss = loss
    }

    /// Only something that loses nothing is called undoing.
    public var sentence: String {
        (loss == nil ? "To undo: " : "Afterwards: ")
            + "\(summary.lowercasedFirst), \(Format.duration(minutes: approximateMinutes))"
    }
}

public enum ActionEffect: Sendable {
    case command(executable: String, arguments: [String])
    /// The links lead to what is removed, and go once they lead nowhere.
    case removePaths([String], links: [String] = [])

    public var shellDescription: String {
        switch self {
        case .command(let executable, let arguments):
            return ([executable] + arguments).map(Self.quoted).joined(separator: " ")
        case .removePaths(let paths, let links):
            return "rm -rf " + (paths + links).map(Self.quoted).joined(separator: " ")
        }
    }

    /// False when what it would remove has gone already. An .ini left on its
    /// own is a line of text, not space to free.
    var hasSomethingToRemove: Bool {
        guard case .removePaths(let paths, _) = self else { return true }
        return paths.contains { !$0.hasSuffix(".ini") && FileManager.default.fileExists(atPath: $0) }
    }

    /// The text can be selected and pasted into a terminal, where a space in a
    /// path would make two paths out of it.
    static func quoted(_ word: String) -> String {
        let isPlain = !word.isEmpty && word.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
                || "-_./:=@%+,".unicodeScalars.contains($0)
        }
        return isPlain ? word : "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public struct CleanupAction: Identifiable, Sendable {
    public let id: String
    public let title: String

    /// What the button says: "Erase", "Wipe", "Delete".
    public let verb: String

    public let frees: Int64
    /// What does not come back because other files seem to use it as well.
    public let staysShared: Int64
    public let restore: RestoreCost
    public let effect: ActionEffect

    /// Whether the item itself stops existing afterwards. Erasing a simulator
    /// destroys its data but the device remains, and the UI needs to know the
    /// difference to decide where to navigate once the action completes.
    public let removesItem: Bool

    /// Room the device needs on disk before it can start again.
    public let spaceToStart: Int64?

    /// The emulator this was worked out for. It is kept here because a later
    /// scan may already show the next one with that name, and the paths in
    /// `effect` lead to its files as well. nil for everything else, where an id
    /// is never used again or stands for the same download.
    public let emulator: EmulatorIdentity?

    public init(
        id: String,
        title: String,
        verb: String,
        frees: Int64,
        staysShared: Int64 = 0,
        restore: RestoreCost,
        effect: ActionEffect,
        removesItem: Bool,
        spaceToStart: Int64? = nil,
        emulator: EmulatorIdentity? = nil
    ) {
        self.id = id
        self.title = title
        self.verb = verb
        self.frees = frees
        self.staysShared = staysShared
        self.restore = restore
        self.effect = effect
        self.removesItem = removesItem
        self.spaceToStart = spaceToStart
        self.emulator = emulator
    }

    /// Whether the item is another emulator than the one this was worked out
    /// for. Not knowing which one that was counts as another.
    public func isOutdated(for item: DiskItem) -> Bool {
        guard let current = item.emulatorIdentity else { return false }
        return emulator?.isSame(as: current) != true
    }
}

public enum ActionError: Error, LocalizedError {
    case isRunning(String)
    /// Another emulator has taken the name since the action was worked out.
    case replaced(String)
    case cannotCheck(String)
    /// Says why, as whole sentences.
    case refused(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .isRunning(let name):
            return "\(name) is running. Quit it first."
        case .replaced(let name):
            return "\(name) was replaced by a newer emulator with the same name. Nothing was changed."
        case .cannotCheck(let devices):
            return "Could not check which \(devices) are running, so nothing was changed. Try again in a moment."
        case .refused(let reason):
            return reason + " Nothing was changed."
        case .commandFailed(let message):
            return message
        }
    }
}

public enum Actions {

    public static func available(for item: DiskItem) -> [CleanupAction] {
        let dataLoss = item.isEmpty ? nil : "The apps and data on it are gone for good"

        switch item.kind {
        case .simulator:
            let udid = identifier(item, prefix: "sim:")
            // Measured apart from the size, which includes what the copies
            // Xcode makes for tests use as well. simctl leaves the logs behind,
            // whichever of the two it does.
            let removal = DiskUsage.removal(of: [item.path])
                ?? DiskUsage.Removal(frees: max(0, item.bytes - item.logBytes))
            return [
                CleanupAction(
                    id: item.id + ":erase",
                    title: "Erase content and settings",
                    verb: "Erase",
                    frees: removal.frees,
                    staysShared: removal.staysShared,
                    restore: RestoreCost(summary: "Reinstall your app", approximateMinutes: 2, loss: dataLoss),
                    effect: .command(executable: "/usr/bin/xcrun", arguments: ["simctl", "erase", udid]),
                    removesItem: false
                ),
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the simulator",
                    verb: "Delete",
                    frees: removal.frees,
                    staysShared: removal.staysShared,
                    restore: RestoreCost(
                        summary: "Recreate the device and reinstall your app", approximateMinutes: 3, loss: dataLoss
                    ),
                    effect: .command(executable: "/usr/bin/xcrun", arguments: ["simctl", "delete", udid]),
                    removesItem: true
                ),
            ]

        case .runtime:
            return [
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the runtime",
                    verb: "Delete",
                    frees: item.bytes,
                    restore: RestoreCost(summary: "Multi-gigabyte download from Apple", approximateMinutes: 8),
                    effect: .command(
                        executable: "/usr/bin/xcrun",
                        arguments: ["simctl", "runtime", "delete", identifier(item, prefix: "runtime:")]
                    ),
                    removesItem: true
                )
            ]

        case .emulator:
            let snapshots = (item.path as NSString).appendingPathComponent("snapshots")
            let snapshotSize = DiskUsage.treeSize(atPath: snapshots)
            let snapshotRemoval = DiskUsage.removal(of: [snapshots]) ?? DiskUsage.Removal()
            let wipe = DiskUsage.removal(of: userDataPaths(item)) ?? DiskUsage.Removal()
            let everything = [item.path] + [item.iniPath].compactMap { $0 }
            let removal = DiskUsage.removal(of: everything) ?? DiskUsage.Removal(frees: item.bytes)
            return [
                CleanupAction(
                    id: item.id + ":snapshots",
                    title: "Delete snapshots",
                    verb: "Delete",
                    frees: snapshotRemoval.frees,
                    staysShared: snapshotRemoval.staysShared,
                    restore: RestoreCost(
                        summary: "The next launch is a cold boot", approximateMinutes: 1,
                        loss: "Its saved snapshots are gone for good"
                    ),
                    effect: .removePaths([snapshots]),
                    removesItem: false,
                    emulator: item.emulatorIdentity
                ),
                CleanupAction(
                    id: item.id + ":wipe",
                    title: "Wipe data",
                    verb: "Wipe",
                    frees: wipe.frees,
                    staysShared: wipe.staysShared,
                    restore: RestoreCost(
                        summary: "Reinstall your app", approximateMinutes: 2,
                        loss: snapshotSize < 1_000_000 ? dataLoss : "The apps, data and snapshots on it are gone for good"
                    ),
                    effect: .removePaths(userDataPaths(item)),
                    removesItem: false,
                    spaceToStart: AndroidScanner.spaceToStart(avdPath: item.path),
                    emulator: item.emulatorIdentity
                ),
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the emulator",
                    verb: "Delete",
                    frees: removal.frees,
                    staysShared: removal.staysShared,
                    restore: RestoreCost(
                        summary: "Recreate it and reinstall your app", approximateMinutes: 5, loss: dataLoss
                    ),
                    effect: .removePaths(everything, links: item.links),
                    removesItem: true,
                    emulator: item.emulatorIdentity
                ),
            ]

        case .systemImage:
            let removal = DiskUsage.removal(of: [item.path]) ?? DiskUsage.Removal(frees: item.bytes)
            return [
                CleanupAction(
                    id: item.id + ":delete",
                    title: "Delete the system image",
                    verb: "Delete",
                    frees: removal.frees,
                    staysShared: removal.staysShared,
                    restore: RestoreCost(summary: "Re-download through sdkmanager", approximateMinutes: 5),
                    effect: .removePaths([item.path], links: item.links),
                    removesItem: true
                )
            ]
        }
    }

    /// Why an action frees so much less than the size of the item. It only
    /// looks that way: macOS says that a file may be shared, not with what.
    public static func sharedNote(for action: CleanupAction, on item: DiskItem) -> String? {
        guard action.staysShared >= 50_000_000 else { return nil }
        let copies = item.kind == .simulator ? "other copies, such as the ones Xcode makes for tests" : "other copies"
        return "\(Format.bytes(action.staysShared)) looks shared with \(copies). "
            + "That only comes back once those are gone too."
    }

    /// Set when an emulator would be left without the room it needs to start
    /// again. Better to hear that before its data is gone than after.
    public static func startWarning(for action: CleanupAction, free: Int64?) -> String? {
        guard let needed = action.spaceToStart, let free else { return nil }
        let left = free + action.frees
        guard left < needed else { return nil }
        return "It needs \(Format.bytes(needed)) free to start again, and this leaves about \(Format.bytes(left))"
    }

    /// The actions worth showing: quickest to recover from first, without the ones
    /// that would give back next to nothing. None for a download that cannot
    /// be deleted or is already on its way out, or while nobody can say what
    /// depends on it.
    public static func offered(for item: DiskItem) -> [CleanupAction] {
        guard item.isUsageKnown, item.isDeletable, !item.isBeingDeleted else { return [] }
        return available(for: item)
            .filter { $0.removesItem || ($0.frees >= 1_000_000 && !item.isEmpty) }
            .sorted { $0.restore.approximateMinutes < $1.restore.approximateMinutes }
    }

    /// What stands in the way of an action: the item itself if it is running,
    /// and, when the item is going away, any running device built on it.
    public static func blockers(for action: CleanupAction, on item: DiskItem, in items: [DiskItem]) -> [DiskItem] {
        let affected = action.removesItem ? Inventory.dependents(of: item, in: items) : []
        return ([item] + affected).filter(\.isRunning)
    }

    /// The commands an action comes down to, for reading rather than running.
    /// Anything that would have to be shut down first is listed too, so a
    /// rehearsal does not stop short at a running device.
    public static func rehearse(_ action: CleanupAction, on item: DiskItem, in items: [DiskItem]) -> String {
        let stops = blockers(for: action, on: item, in: items).map(DeviceControl.stopDescription)
        return (stops + [action.effect.shellDescription]).joined(separator: "\n")
    }

    /// SAFETY GATE. Nothing is touched unless a caller says `dryRun: false`;
    /// otherwise this only returns the command it would have run. It is an
    /// argument rather than a setting so that nothing can change it halfway,
    /// and so a caller always knows which of the two has happened.
    ///
    /// Seven guards stand in front of every effect: the item must be one that
    /// can be deleted, what depends on it must be known, an emulator must still
    /// be the one the action was worked out for, no other emulator may live in
    /// the same folder, the item must not be running, nothing built on it may
    /// be running if it is being deleted, and a runtime is never removed out
    /// from under a live Xcode.
    /// `items` is the whole scan so that no caller can forget the others.
    @discardableResult
    public static func perform(
        _ action: CleanupAction, on item: DiskItem, in items: [DiskItem], dryRun: Bool = true
    ) throws -> String {
        guard item.isDeletable else {
            throw ActionError.refused((item.undeletableReason ?? "\(item.name) cannot be deleted") + ".")
        }
        guard item.isUsageKnown else {
            throw ActionError.refused(Inventory.unknownUsage(of: item, in: items))
        }
        if action.isOutdated(for: item) || action.emulator?.isStillOnDisk == false {
            throw ActionError.replaced(item.name)
        }
        if let note = Inventory.sharedFolderNote(of: item, in: items) { throw ActionError.refused(note) }
        if let blocker = blockers(for: action, on: item, in: items).first {
            throw ActionError.isRunning(blocker.name)
        }

        if item.kind == .runtime {
            switch Shell.isProcessRunning("Xcode") {
            case .some(false): break
            case .some(true): throw ActionError.isRunning("Xcode")
            case .none: throw ActionError.refused("Could not check whether Xcode is running.")
            }
        }

        let description = action.effect.shellDescription
        if dryRun { return "DRY RUN: " + description }

        // Android has nothing like simctl to refuse on its own, so the files
        // themselves are asked. For an image that also catches an emulator
        // kept where Silt does not look.
        if item.platform == .android {
            switch AndroidScanner.isInUse(folder: item.path) {
            case .some(false): break
            case .some(true):
                throw ActionError.isRunning(item.isBase ? "An emulator using \(item.name)" : item.name)
            case .none: throw ActionError.cannotCheck("emulators")
            }
        }

        switch action.effect {
        case .command(let executable, let arguments):
            let result = try Shell.run(executable, arguments, limit: .leave(after: 300))
            guard result.ok else {
                let message = result.stderr.isEmpty ? result.stdout : result.stderr
                throw ActionError.commandFailed(message)
            }
        case .removePaths(let paths, let links):
            for path in paths where FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
            // Whatever has come to stand there since is not a dead link.
            for link in links where DiskUsage.isLink(link) && !FileManager.default.fileExists(atPath: link) {
                try FileManager.default.removeItem(atPath: link)
            }
        }
        return description
    }

    /// `perform` for an action someone has confirmed, and a sentence that says
    /// what came of it. `shown` is the scan the confirmation was drawn from.
    ///
    /// That scan can be minutes old, so the devices are listed again first. A
    /// device that has come to need the item since is one the confirmation did
    /// not name, so the answer to it no longer counts. One that has gone only
    /// makes the action safer.
    @discardableResult
    public static func performConfirmed(
        _ action: CleanupAction,
        on item: DiskItem,
        shown: [DiskItem],
        simctl: SimctlScanner = SimctlScanner(),
        android: AndroidScanner = AndroidScanner(),
        dryRun: Bool = true
    ) throws -> String {
        let current = try DeviceControl.refreshed(shown, for: item.platform, simctl: simctl, android: android)
        let listed = current.first { $0.id == item.id }
        let subject = listed ?? item

        // Someone else may have been first. There is nothing wrong with that,
        // but nothing was freed here either.
        let alreadyGone = "\(action.title): \(item.name). Already gone, so nothing was freed."
        if item.kind == .simulator, listed == nil, !dryRun { return alreadyGone }
        let hadSomethingToRemove = action.effect.hasSomethingToRemove

        if action.removesItem {
            let named = Set(Inventory.dependents(of: item, in: shown).map(\.id))
            let added = Inventory.dependents(of: subject, in: current).filter { !named.contains($0.id) }
            if !added.isEmpty {
                throw ActionError.refused("\(item.name) is now needed by \(Inventory.names(of: added)).")
            }
        }
        let description = try perform(action, on: subject, in: current, dryRun: dryRun)
        if dryRun { return description }
        return hadSomethingToRemove
            ? "\(action.title): \(item.name). Freed about \(Format.bytes(action.frees))." : alreadyGone
    }

    // MARK: - Helpers

    private static func identifier(_ item: DiskItem, prefix: String) -> String {
        item.id.hasPrefix(prefix) ? String(item.id.dropFirst(prefix.count)) : item.id
    }

    /// The snapshots go too, because they belong to the data that is wiped.
    /// `userdata.img` stays: it is the factory state an emulator starts from.
    /// Android Studio does both the same way.
    private static func userDataPaths(_ item: DiskItem) -> [String] {
        [
            "userdata-qemu.img", "userdata-qemu.img.qcow2", "userdata.img.qcow2",
            "cache.img", "cache.img.qcow2", "snapshots",
        ].map { (item.path as NSString).appendingPathComponent($0) }
    }
}
