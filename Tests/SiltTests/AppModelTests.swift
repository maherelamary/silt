import XCTest
@testable import Silt
@testable import SiltCore

/// What the panel shows, and when, around everything a user can set off.
///
/// `simctl` is a script here that only knows a made-up simulator, and the
/// emulators are folders in a temporary place. Live actions are only ever
/// confirmed for those emulators: for a simulator they would run the real one.
@MainActor
final class AppModelTests: XCTestCase {

    private var root: URL!
    private var model: AppModel!

    /// Long enough to tell what happens before a scan is done from what
    /// happens after. Only a scan lists the runtimes, so the list of devices
    /// that follows that is the one that is held up, after it was read.
    private static let scanTime = 1.0

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("silt-model-\(UUID().uuidString)")
        for name in ["A", "B"] {
            let folder = root.appendingPathComponent("avd/\(name).avd")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(count: 5_000_000).write(to: folder.appendingPathComponent("userdata-qemu.img"))
            try write("path=\(folder.path)\n", to: "avd/\(name).ini")
        }
        try write("Booted", to: "state")
        try write("0", to: "exit")
        try write("", to: "calls")
        try write("""
            #!/bin/sh
            cd '\(root.path)'
            echo "$*" >> calls
            case "$2" in
            runtime) touch scanning; echo '{}' ;;
            shutdown) [ "$(cat exit)" = 0 ] && printf Shutdown > state; exit "$(cat exit)" ;;
            list) state=$(cat state)
              [ -f scanning ] && rm scanning && sleep \(Self.scanTime)
              echo '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[
              {"udid":"FAKE","name":"iPhone","dataPathSize":60000000,"state":"'"$state"'"}]}}' ;;
            *) exit 1 ;;
            esac
            """, to: "xcrun")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("xcrun").path
        )

        var simctl = SimctlScanner()
        simctl.xcrun = root.appendingPathComponent("xcrun").path
        simctl.devicesFolder = root.path
        model = AppModel(
            store: HistoryStore(directory: root.appendingPathComponent("history")),
            scanner: DeviceScanner(
                simctl: simctl,
                android: AndroidScanner(
                    avdHome: root.appendingPathComponent("avd").path, sdkHome: root.appendingPathComponent("sdk").path
                )
            )
        )
        model.scan()
        await wait { self.model.lastScan != nil }
        XCTAssertEqual(Set(model.items.map(\.id)), ["sim:FAKE", "avd:A", "avd:B"])
    }

    override func tearDown() async throws {
        await wait { !self.model.isScanning }
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func calls() throws -> [String] {
        try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    private func wait(line: UInt = #line, until done: () -> Bool) async {
        let limit = Date().addingTimeInterval(30)
        while !done() {
            guard Date() < limit else { return XCTFail("waited too long", line: line) }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// A scan that has read which devices there are, but is not done yet.
    private func startScan() async throws {
        let before = try calls().count
        model.scan()
        await wait {
            (try? self.calls().count) ?? 0 >= before + 2
                && !FileManager.default.fileExists(atPath: self.root.appendingPathComponent("scanning").path)
        }
        XCTAssertTrue(model.isScanning)
    }

    private func item(_ id: String) throws -> DiskItem { try XCTUnwrap(model.item(for: id)) }

    private func confirm(_ suffix: String, on id: String) throws {
        let item = try item(id)
        XCTAssertEqual(item.kind, .emulator, "a simulator would get the real simctl")
        let action = try XCTUnwrap(Actions.available(for: item).first { $0.id.hasSuffix(suffix) })
        model.confirm(action, on: item)
        model.commitPendingAction()
    }

    /// Checks something the moment the outcome is there, and then all the way
    /// until the panel has come to rest.
    private func holds(_ what: String, line: UInt = #line, _ isRight: () throws -> Bool) async rethrows {
        await wait(line: line) { self.model.outcome != nil }
        XCTAssertTrue(model.isScanning, "nothing left to check", line: line)
        repeat {
            guard try isRight() else {
                return XCTFail(what + (model.isScanning ? " while it scans" : " after the scan"), line: line)
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        } while model.isScanning
        XCTAssertTrue(try isRight(), what + " in the end", line: line)
    }

    // MARK: - Quitting a device

    func testADeviceThatWasQuitIsNotShownAsRunning() async throws {
        model.dryRun = false
        model.stop(try item("sim:FAKE"))
        try await holds("it still says running") { try !item("sim:FAKE").isRunning }
        XCTAssertEqual(model.outcome, .completed("Shut down iPhone"))
        XCTAssertGreaterThanOrEqual(try item("sim:FAKE").bytes, 60_000_000, "its size is still known")
    }

    /// The panel scans whenever it is opened, so this is the usual case.
    func testAnOlderScanDoesNotBringARunningDeviceBack() async throws {
        model.dryRun = false
        try await startScan()
        model.stop(try item("sim:FAKE"))
        try await holds("it says running again") { try !item("sim:FAKE").isRunning }
        XCTAssertEqual(try calls().filter { $0.contains("runtime") }.count, 3, "scanned again after the older one")
    }

    /// Quitting is asked for from inside the confirmation, which then has to
    /// let the user carry on.
    func testAConfirmationIsUnblockedByQuitting() async throws {
        model.dryRun = false
        let simulator = try item("sim:FAKE")
        let erase = try XCTUnwrap(Actions.available(for: simulator).first)
        model.confirm(erase, on: simulator)
        XCTAssertFalse(Actions.blockers(for: erase, on: simulator, in: model.items).isEmpty)

        model.stop(simulator)
        try await holds("still blocked") {
            try Actions.blockers(for: erase, on: item("sim:FAKE"), in: model.items).isEmpty
        }
        XCTAssertEqual(model.pendingAction?.id, erase.id, "the question is still there")
        model.cancelPendingAction()
    }

    func testAFailedQuitShowsWhatIsTrue() async throws {
        model.dryRun = false
        try write("1", to: "exit")
        model.stop(try item("sim:FAKE"))
        try await holds("it is still running") { try item("sim:FAKE").isRunning }
        guard case .failed = model.outcome else { return XCTFail("\(String(describing: model.outcome))") }
        XCTAssertFalse(model.isStopping)
    }

    // MARK: - Actions

    func testADeletedDeviceIsGoneAtOnce() async throws {
        model.dryRun = false
        model.select(try item("avd:A"))
        try confirm(":delete", on: "avd:A")
        await holds("it is still listed") { model.item(for: "avd:A") == nil && model.selectedID == nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("avd/A.avd").path))
        XCTAssertNotNil(model.item(for: "avd:B"), "the other one was not touched")
    }

    func testAnOlderScanDoesNotBringADeletedDeviceBack() async throws {
        model.dryRun = false
        try await startScan()
        try confirm(":delete", on: "avd:A")
        await holds("it came back") { model.item(for: "avd:A") == nil }
    }

    func testAWipedDeviceHasItsNewSizeAtOnce() async throws {
        model.dryRun = false
        model.select(try item("avd:B"))
        await wait { !self.model.detailEntries.isEmpty }
        try confirm(":wipe", on: "avd:B")
        try await holds("it has the old size") { try item("avd:B").bytes < 1_000_000 }
        XCTAssertEqual(model.selectedID, "avd:B", "it is still there, so its screen stays open")
        await wait { !self.model.isLoadingDetail }
        XCTAssertTrue(model.detailEntries.isEmpty, "so does the breakdown")
    }

    func testARefusedActionLeavesEverythingInPlace() async throws {
        model.dryRun = false
        // Another emulator that turns out to live in the same folder.
        let ini = try String(contentsOf: root.appendingPathComponent("avd/A.ini"), encoding: .utf8)
        try write(ini, to: "avd/C.ini")
        try confirm(":delete", on: "avd:A")
        try await holds("it is still there") { try item("avd:A").bytes >= 5_000_000 }
        guard case .failed = model.outcome else { return XCTFail("\(String(describing: model.outcome))") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("avd/A.avd").path))
    }

    // MARK: - An emulator made again under the same name

    /// Deletes A and makes a new one, the way Android Studio does.
    private func replaceA() throws {
        let folder = root.appendingPathComponent("avd/A.avd")
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.removeItem(at: root.appendingPathComponent("avd/A.ini"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 7_000_000).write(to: folder.appendingPathComponent("userdata-qemu.img"))
        try write("path=\(folder.path)\n", to: "avd/A.ini")
    }

    private func checkTheNewOneIsThere(line: UInt = #line) {
        for name in ["avd/A.ini", "avd/A.avd/userdata-qemu.img"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path), name, line: line)
        }
        XCTAssertEqual(
            model.outcome, .failed("A was replaced by a newer emulator with the same name. Nothing was changed."), line: line
        )
    }

    /// The page alone is enough: what it offers was worked out before.
    func testAPageLeftOpenDoesNotReachTheNewEmulator() async throws {
        model.dryRun = false
        model.select(try item("avd:A"))
        await wait { !self.model.detailActions.isEmpty }
        try replaceA()

        func delete() throws {
            model.confirm(try XCTUnwrap(model.detailActions.first { $0.id.hasSuffix(":delete") }), on: try item("avd:A"))
            model.commitPendingAction()
        }
        try delete()
        await wait { self.model.activity == nil && !self.model.isScanning && !self.model.isLoadingDetail }
        checkTheNewOneIsThere()
        XCTAssertGreaterThanOrEqual(try item("avd:A").bytes, 7_000_000, "the page is about the new one now")

        try delete()
        await wait { self.model.activity == nil && !self.model.isScanning }
        XCTAssertNil(model.item(for: "avd:A"), "and so is the next answer")
    }

    /// The panel scans when it is opened again, with the question still there.
    func testAConfirmationClosesWhenItsEmulatorIsReplaced() async throws {
        model.dryRun = false
        let old = try item("avd:A"), other = try item("avd:B")
        let delete = try XCTUnwrap(Actions.available(for: old).last)
        model.confirm(delete, on: old)
        try replaceA()
        model.scan()
        await wait { !self.model.isScanning }
        XCTAssertNil(model.pendingAction)
        checkTheNewOneIsThere()

        model.confirm(try XCTUnwrap(Actions.available(for: other).last), on: other)
        model.scan()
        await wait { !self.model.isScanning }
        XCTAssertEqual(model.pendingAction?.itemID, "avd:B", "that one is still the same")
        model.cancelPendingAction()
    }

    /// Quitting waits for this. A wipe removes several files, and an emulator
    /// that has lost only some of them may not start.
    func testQuittingWaitsForTheActionUnderWay() async throws {
        var ran = false
        model.whenIdle { ran = true }
        XCTAssertTrue(ran, "nothing to wait for")

        model.dryRun = false
        var isIdle: Bool?, isWiped: Bool?, calls = 0
        let data = root.appendingPathComponent("avd/B.avd/userdata-qemu.img").path
        try confirm(":wipe", on: "avd:B")
        model.whenIdle {
            calls += 1
            isIdle = self.model.activity == nil
            isWiped = !FileManager.default.fileExists(atPath: data)
        }
        XCTAssertEqual(calls, 0, "it is still being wiped")
        await wait { calls > 0 }
        XCTAssertEqual(isWiped, true)
        XCTAssertEqual(isIdle, true, "or quitting would wait again")

        try confirm(":delete", on: "avd:A")
        await wait { self.model.activity == nil }
        XCTAssertEqual(calls, 1, "asked for once, done once")
    }

    // MARK: - Dry run

    func testADryRunChangesNothing() async throws {
        XCTAssertTrue(model.dryRun, "it is on after every start")
        let before = model.items.map(\.bytes), called = try calls()
        try confirm(":delete", on: "avd:A")
        guard case .rehearsed(let command) = model.outcome else { return XCTFail("\(String(describing: model.outcome))") }
        XCTAssertTrue(command.hasPrefix("rm -rf "))

        model.dismissOutcome()
        model.stop(try item("sim:FAKE"))
        await wait { self.model.outcome != nil }
        guard case .rehearsed = model.outcome else { return XCTFail("\(String(describing: model.outcome))") }
        XCTAssertTrue(try item("sim:FAKE").isRunning)
        XCTAssertFalse(model.isScanning, "nothing changed, so there is nothing to look for")
        XCTAssertEqual(try calls(), called)
        XCTAssertEqual(model.items.map(\.bytes), before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("avd/A.avd/userdata-qemu.img").path))
    }
}
