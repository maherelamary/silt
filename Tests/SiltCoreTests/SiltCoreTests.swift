import XCTest
@testable import SiltCore

final class SiltCoreTests: XCTestCase {

    func testPrettyRuntimeName() {
        XCTAssertEqual(
            SimctlScanner.prettyRuntimeName("com.apple.CoreSimulator.SimRuntime.iOS-18-4"),
            "iOS 18.4"
        )
        XCTAssertEqual(
            SimctlScanner.prettyRuntimeName("com.apple.CoreSimulator.SimRuntime.watchOS-11-0"),
            "watchOS 11.0"
        )
    }

    func testReadIniSkipsCommentsAndBlankLines() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("config-\(UUID().uuidString).ini")
        try """
        # written by the avd manager

        image.sysdir.1 = system-images/android-34/google_apis/arm64-v8a/
        abi.type=arm64-v8a
        """.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let values = AndroidScanner.readIni(at: url.path)
        XCTAssertEqual(values["abi.type"], "arm64-v8a")
        XCTAssertEqual(values["image.sysdir.1"], "system-images/android-34/google_apis/arm64-v8a/")
        XCTAssertEqual(values.count, 2)
    }

    func testGrowthNeedsTwoComparablePoints() {
        let now = Date()
        let earlier = Snapshot(
            takenAt: now.addingTimeInterval(-9 * 86_400),
            sizes: ["avd:Pixel_7": 12_000_000_000]
        )
        let latest = Snapshot(takenAt: now, sizes: ["avd:Pixel_7": 18_000_000_000])

        XCTAssertNil(HistoryStore.growth(for: "avd:Pixel_7", in: [latest], days: 30, now: now))

        let growth = HistoryStore.growth(for: "avd:Pixel_7", in: [earlier, latest], days: 30, now: now)
        XCTAssertEqual(growth?.bytes, 6_000_000_000)
        XCTAssertEqual(growth?.days, 9)
    }

    func testSeriesIsCappedAndKeepsTheEnds() {
        let snapshots = (0..<40).map {
            Snapshot(
                takenAt: Date().addingTimeInterval(Double($0) * 3600),
                sizes: ["x": Int64($0)]
            )
        }
        let series = HistoryStore.series(for: "x", in: snapshots, maximumPoints: 12)
        XCTAssertEqual(series.count, 12)
        XCTAssertEqual(series.first, 0)
        XCTAssertEqual(series.last, 39)
    }

    /// The reason this app measures allocated size rather than logical size:
    /// qcow2 images and simulator runtime disk images are sparse, so a naive
    /// sum would promise back space that is not actually there.
    func testSparseFileIsMeasuredByAllocatedSize() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sparse-\(UUID().uuidString).img")
        FileManager.default.createFile(atPath: url.path, contents: nil)

        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 1_000_000_000)
        try handle.close()
        defer { try? FileManager.default.removeItem(at: url) }

        let allocated = DiskUsage.allocated(atPath: url.path)?.bytes ?? -1
        XCTAssertGreaterThanOrEqual(allocated, 0)
        XCTAssertLessThan(allocated, 10_000_000, "a 1 GB sparse file must not be counted as 1 GB")
    }

    func testTreeSizeCountsAHardlinkOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tree-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let original = directory.appendingPathComponent("a.bin")
        try Data(repeating: 0xAB, count: 200_000).write(to: original)
        try FileManager.default.linkItem(
            at: original,
            to: directory.appendingPathComponent("b.bin")
        )

        let size = DiskUsage.treeSize(atPath: directory.path)
        XCTAssertLessThan(size, 400_000, "the same inode reached twice must only be counted once")
        XCTAssertGreaterThan(size, 100_000)
    }

    func testDryRunIsOnByDefault() {
        XCTAssertTrue(Actions.dryRun, "shipping with deletion armed would be a bad default")
    }

    func testDeltaCarriesASign() {
        XCTAssertTrue(Format.delta(6_000_000_000).hasPrefix("+"))
        XCTAssertTrue(Format.delta(-6_000_000_000).hasPrefix("-"))
        XCTAssertEqual(Format.delta(0), "no change")
    }

    /// `simctl erase` resets the data container but leaves the device's logs
    /// alone, so erase must not promise the log bytes back. Deleting the
    /// device does take everything.
    func testEraseDoesNotClaimBackLogBytes() {
        let item = DiskItem(
            id: "sim:ABC-123",
            name: "iPhone 16 Pro",
            detail: "iOS 18.4",
            platform: .ios,
            kind: .simulator,
            path: "/tmp/does-not-exist",
            bytes: 12_000_000_000,
            logBytes: 2_000_000_000
        )
        let actions = Actions.available(for: item)
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":erase") }?.frees, 10_000_000_000)
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":delete") }?.frees, 12_000_000_000)
    }

    func testDryRunReportsTheCommandItWouldHaveRun() throws {
        let item = DiskItem(
            id: "sim:ABC-123",
            name: "iPhone 16 Pro",
            detail: "iOS 18.4",
            platform: .ios,
            kind: .simulator,
            path: "/tmp/does-not-exist",
            bytes: 1
        )
        let erase = try XCTUnwrap(Actions.available(for: item).first)
        XCTAssertEqual(
            try Actions.perform(erase, on: item),
            "DRY RUN: /usr/bin/xcrun simctl erase ABC-123"
        )
    }

    func testPerformRefusesARunningDevice() throws {
        var item = DiskItem(
            id: "sim:ABC-123",
            name: "iPhone 16 Pro",
            detail: "iOS 18.4",
            platform: .ios,
            kind: .simulator,
            path: "/tmp/does-not-exist",
            bytes: 1
        )
        item.isRunning = true
        let erase = try XCTUnwrap(Actions.available(for: item).first)
        XCTAssertThrowsError(try Actions.perform(erase, on: item))
    }

    /// The panel decides where to navigate afterwards from `removesItem`, so
    /// it must not drift into meaning the same thing as `isDestructive`.
    /// Erasing a simulator is destructive; the device survives it.
    func testOnlyDeletionRemovesTheItem() {
        let simulator = DiskItem(
            id: "sim:ABC-123", name: "iPhone 16 Pro", detail: "iOS 18.4",
            platform: .ios, kind: .simulator, path: "/tmp/does-not-exist", bytes: 1
        )
        let actions = Actions.available(for: simulator)

        let erase = actions.first { $0.id.hasSuffix(":erase") }
        XCTAssertEqual(erase?.isDestructive, false)
        XCTAssertEqual(erase?.removesItem, false)

        let delete = actions.first { $0.id.hasSuffix(":delete") }
        XCTAssertEqual(delete?.isDestructive, true)
        XCTAssertEqual(delete?.removesItem, true)
    }

    func testWipingAnEmulatorKeepsIt() {
        let emulator = DiskItem(
            id: "avd:Pixel_7", name: "Pixel_7", detail: "API 34",
            platform: .android, kind: .emulator,
            path: "/tmp/does-not-exist/Pixel_7.avd", bytes: 1
        )
        let actions = Actions.available(for: emulator)
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":snapshots") }?.removesItem, false)
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":wipe") }?.removesItem, false)
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":delete") }?.removesItem, true)
    }

    func testOnlyRunningDevicesCanBeStopped() {
        func item(_ kind: ItemKind, running: Bool) -> DiskItem {
            DiskItem(
                id: "x:1", name: "n", detail: "", platform: .ios, kind: kind,
                path: "/tmp/does-not-exist", bytes: 1, isRunning: running
            )
        }
        XCTAssertTrue(DeviceControl.canStop(item(.simulator, running: true)))
        XCTAssertTrue(DeviceControl.canStop(item(.emulator, running: true)))
        XCTAssertFalse(DeviceControl.canStop(item(.simulator, running: false)))
        // A runtime is not a device; there is nothing to shut down.
        XCTAssertFalse(DeviceControl.canStop(item(.runtime, running: true)))
    }

    /// Never a signal to a process: a qcow2 image half-written by a SIGKILL is
    /// the corruption this app exists to avoid causing.
    func testStoppingASimulatorShutsItDown() throws {
        let simulator = DiskItem(
            id: "sim:ABC-123", name: "iPhone 16 Pro", detail: "iOS 18.4",
            platform: .ios, kind: .simulator, path: "/tmp/does-not-exist",
            bytes: 1, isRunning: true
        )
        XCTAssertEqual(
            try DeviceControl.stop(simulator),
            "DRY RUN: /usr/bin/xcrun simctl shutdown ABC-123"
        )
    }

    func testAnAVDWithNoLockIsNotRunning() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Empty-\(UUID().uuidString).avd")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertFalse(AndroidScanner.isRunning(avdPath: directory.path, name: "Empty"))
    }
}
