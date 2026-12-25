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

        let values = try XCTUnwrap(AndroidScanner.readIni(at: url.path))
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

    /// An emulator made under the name of a deleted one has the same id. Its
    /// growth used to be measured against the old one: -12 GB for a gain of 5.
    func testARecreatedEmulatorStartsItsOwnHistory() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 86_400.0, gigabyte: Int64 = 1_000_000_000
        func emulator(_ name: String, _ size: Int64) -> DiskItem {
            DiskItem(
                id: "avd:" + name, name: name, detail: "", platform: .android, kind: .emulator,
                path: "/tmp/does-not-exist", bytes: size * gigabyte
            )
        }
        // When each scan ran and what it found, and when the new one was made.
        let cases: [(name: String, scans: [(TimeInterval, Int64?)], made: TimeInterval)] = [
            ("a scan found it gone", [(0, 20), (day, nil), (2 * day, 3), (5 * day, 8)], 1.5 * day),
            ("replaced within the hour", [(0, 20), (day, 20), (day + 300, nil), (day + 900, 3), (5 * day, 8)], day + 600),
            ("no scan in between", [(0, 20), (2 * day, 3), (5 * day, 8)], day),
        ]
        for (name, scans, made) in cases {
            let store = temporaryStore()
            for (time, size) in scans {
                let found = [emulator("Other", 1)] + (size.map { [emulator("Pixel", $0)] } ?? [])
                store.record(found, at: start.addingTimeInterval(time))
            }
            // Read back, because the file keeps whole seconds only.
            let rows = store.load(), now = start.addingTimeInterval(5 * day), since = start.addingTimeInterval(made)
            XCTAssertEqual(
                HistoryStore.growth(for: "avd:Pixel", in: rows, days: 30, since: since, now: now)?.bytes, 5 * gigabyte, name
            )
            XCTAssertEqual(
                HistoryStore.points(for: "avd:Pixel", in: rows, days: 30, maximumPoints: 12, since: since, now: now).map(\.bytes),
                [3 * gigabyte, 8 * gigabyte], name
            )
            XCTAssertNil(HistoryStore.growth(for: "avd:Pixel", in: rows, days: 30, since: now, now: now), "only one size is its own")
            // One that was there all along keeps its whole history.
            XCTAssertEqual(
                HistoryStore.points(for: "avd:Other", in: rows, days: 30, maximumPoints: 12, since: start, now: now).count,
                rows.count, name
            )
        }
    }

    func testPointsAreCappedAndKeepTheEnds() {
        let now = Date()
        let snapshots = (0..<40).map {
            Snapshot(takenAt: now.addingTimeInterval(Double($0 - 39) * 3600), sizes: ["x": Int64($0)])
        }
        let points = HistoryStore.points(for: "x", in: snapshots, days: 30, maximumPoints: 12, now: now)
        XCTAssertLessThanOrEqual(points.count, 12)
        XCTAssertEqual(points.first?.bytes, 0)
        XCTAssertEqual(points.last?.bytes, 39)
        XCTAssertEqual(points.map(\.date), points.map(\.date).sorted())
    }

    /// Scans bunch up on the days the panel was open. One busy hour must not
    /// take over a chart that covers a month.
    func testPointsAreSpreadByTimeNotByScan() {
        let now = Date()
        let busyHour = (0..<50).map {
            Snapshot(takenAt: now.addingTimeInterval(-20 * 86_400 + Double($0) * 60), sizes: ["x": 1])
        }
        let later = [10.0, 5, 0].map {
            Snapshot(takenAt: now.addingTimeInterval(-$0 * 86_400), sizes: ["x": 2])
        }
        let points = HistoryStore.points(for: "x", in: busyHour + later, days: 30, maximumPoints: 12, now: now)
        XCTAssertEqual(points.filter { $0.bytes == 2 }.count, 3)
        XCTAssertLessThanOrEqual(points.filter { $0.bytes == 1 }.count, 2)
    }

    /// The header once read "+1.7 GB" while the disk had lost 7.5, because it
    /// only added up the items that were still there.
    func testNetChangeCountsWhatWasDeleted() {
        let now = Date()
        let before = Snapshot(takenAt: now.addingTimeInterval(-10 * 86_400), sizes: ["a": 5_000, "gone": 9_000])
        let after = Snapshot(takenAt: now, sizes: ["a": 7_000])

        let change = HistoryStore.netChange(in: [before, after], days: 30, now: now)
        XCTAssertEqual(change?.bytes, -7_000)
        XCTAssertEqual(change?.days, 10)
        XCTAssertNil(HistoryStore.netChange(in: [after], days: 30, now: now))
    }

    func testScansWithinAnHourShareARow() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HistoryStore(directory: directory)
        let hour = Date(timeIntervalSince1970: 1_800_000_000)   // on the hour

        func item(_ bytes: Int64) -> DiskItem { simulator("A", bytes: bytes) }
        store.record([item(1)], at: hour)
        store.record([item(2)], at: hour.addingTimeInterval(1_800))
        store.record([item(3)], at: hour.addingTimeInterval(3_600))

        XCTAssertEqual(store.load().map { $0.sizes["sim:A"] }, [2, 3])
    }

    private func temporaryStore() -> HistoryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return HistoryStore(directory: directory)
    }

    /// The rescan after an erase lands in the same hour. If it replaced the
    /// row before it, nothing would show how big the device had become.
    func testACleanupKeepsTheRowBeforeIt() {
        let store = temporaryStore()
        let hour = Date(timeIntervalSince1970: 1_800_000_000)
        let gb: Int64 = 1_000_000_000
        for (minute, size) in [(0, 40), (10, 44), (12, 38), (20, 39)] {
            store.record([simulator("A", bytes: Int64(size) * gb)], at: hour.addingTimeInterval(Double(minute) * 60))
        }
        XCTAssertEqual(store.load().map { $0.sizes["sim:A"] }, [44 * gb, 39 * gb])

        store.record([], at: hour.addingTimeInterval(30 * 60))
        XCTAssertEqual(store.load().count, 3, "deleting something is a cleanup too")
    }

    func testAFailedScanKeepsTheLastKnownSizes() {
        let store = temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let image = DiskItem(
            id: "sysimg:x", name: "Android 16", detail: "", platform: .android, kind: .systemImage, path: "", bytes: 5
        )
        store.record([simulator("A", bytes: 20), runtime("R", provides: "ios"), image], at: start)
        let rows = store.record([image], unread: [.simulator, .runtime], at: start.addingTimeInterval(86_400))

        XCTAssertEqual(rows.last?.sizes, ["sim:A": 20, "runtime:R": 8_000_000_000, "sysimg:x": 5])
        XCTAssertNil(rows.last?.missing)
        XCTAssertEqual(HistoryStore.netChange(in: rows, days: 30, now: start.addingTimeInterval(86_400))?.bytes, 0)
    }

    /// With nothing to fall back on the row is marked, so simulators that turn
    /// up once simctl answers again are not reported as growth.
    func testSizesThatWereNeverReadAreNotGrowth() {
        let store = temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000), later = start.addingTimeInterval(86_400)
        store.record([], unread: [.simulator], at: start)
        let rows = store.record([simulator("A", bytes: 20_000_000_000)], at: later)

        XCTAssertEqual(store.load().first?.missing, [.simulator])
        XCTAssertNil(HistoryStore.netChange(in: rows, days: 30, now: later))
    }

    func testRowsFromBeforeTheMissingFieldStillLoad() throws {
        let store = temporaryStore()
        try FileManager.default.createDirectory(
            at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(#"[{"sizes":{"sim:A":7},"takenAt":"2026-12-24T08:55:14Z"}]"#.utf8).write(to: store.fileURL)
        XCTAssertEqual(store.load().first?.sizes, ["sim:A": 7])
    }

    /// One bad row used to empty the whole file at the next scan.
    func testAnUnreadableRowCostsOnlyThatRow() throws {
        let store = temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for hour in 0..<5 {
            store.record([simulator("A", bytes: Int64(hour))], at: start.addingTimeInterval(Double(hour) * 3_600))
        }
        let folder = store.fileURL.deletingLastPathComponent()
        func setAside() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("history-damaged") }
        }
        let good = try String(contentsOf: store.fileURL, encoding: .utf8)
        let row = try XCTUnwrap(good.range(of: "\"sizes\""))
        let bad = good.replacingCharacters(in: row, with: "\"missing\" : [\"somethingNew\"], \"sizes\"")
        try Data(bad.utf8).write(to: store.fileURL)

        XCTAssertEqual(store.load().count, 4)
        store.record([simulator("A", bytes: 9)], at: start.addingTimeInterval(50 * 3_600))
        XCTAssertEqual(store.load().count, 5)
        let copy = try XCTUnwrap(setAside().first)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(copy), encoding: .utf8), bad)

        try Data("not json".utf8).write(to: store.fileURL)
        store.record([simulator("A", bytes: 9)], at: start.addingTimeInterval(60 * 3_600))
        XCTAssertEqual(store.load().count, 1)
        XCTAssertEqual(try setAside().count, 2)
        store.record([simulator("A", bytes: 9)], at: start.addingTimeInterval(70 * 3_600))
        XCTAssertEqual(try setAside().count, 2, "a sound file is not set aside")
    }

    /// An emulator on a disk that is not connected keeps its last known size.
    func testASingleUnreadDeviceKeepsItsSize() {
        let store = temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000), later = start.addingTimeInterval(86_400)
        func emulator(_ id: String, _ bytes: Int64) -> DiskItem {
            DiskItem(id: "avd:" + id, name: id, detail: "", platform: .android, kind: .emulator, path: "", bytes: bytes)
        }
        let before = [emulator("Here", 5), emulator("Away", 7), emulator("Deleted", 9)]
        store.record(before, at: start)
        let rows = store.record([emulator("Here", 6)], unreadIDs: ["avd:Away"], at: later)
        XCTAssertEqual(rows.last?.sizes, ["avd:Here": 6, "avd:Away": 7])
        XCTAssertNil(rows.last?.missing)

        let filled = ScanResult(items: [emulator("Here", 6)], unreadIDs: ["avd:Away"]).filled(from: before)
        XCTAssertEqual(filled.map(\.id), ["avd:Away", "avd:Here"], "what was deleted stays deleted")

        XCTAssertEqual(store.record([], unreadIDs: ["avd:New"], at: later.addingTimeInterval(86_400)).last?.missing, [.emulator])
    }

    func testThinningKeepsThePeak() {
        let now = Date()
        let snapshots = (0..<300).map { index in
            Snapshot(
                takenAt: now.addingTimeInterval(Double(index - 299) * 2 * 3_600),
                sizes: ["x": index == 151 ? 20_000 : 5_000]
            )
        }
        let points = HistoryStore.points(for: "x", in: snapshots, days: 30, maximumPoints: 60, now: now)
        XCTAssertLessThanOrEqual(points.count, 60)
        XCTAssertEqual(points.map(\.bytes).max(), 20_000)
    }

    func testChangeReadsAsASentence() {
        let day = 86_400.0
        XCTAssertEqual(Format.change(-12_900_000_000, over: 30 * day), "12.9 GB less than 30 days ago")
        XCTAssertEqual(Format.change(1_700_000_000, over: day), "1.7 GB more than yesterday")
        XCTAssertEqual(Format.change(-3_000_000, over: 30 * day), "About the same as 30 days ago")
    }

    /// Two scans on the first day used to be compared with "yesterday".
    func testChangeWithinADaySaysHowLongAgo() {
        XCTAssertEqual(Format.change(200_000_000, over: 15 * 60), "200 MB more than 15 minutes ago")
        XCTAssertEqual(Format.change(200_000_000, over: 3_600), "200 MB more than an hour ago")
        XCTAssertEqual(Format.change(200_000_000, over: 5 * 3_600), "200 MB more than 5 hours ago")
        XCTAssertEqual(Format.change(200_000_000, over: 0), "200 MB more than a minute ago")
        XCTAssertEqual(Format.change(0, over: 20 * 60), "The same as 20 minutes ago")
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

    func testAListOfDevicesUpdatesWhatIsShown() {
        var running = simulator("1", bytes: 7), other = simulator("3", bytes: 5)
        running.isRunning = true
        other.isRunning = true
        let shown = [running, simulator("2", bytes: 6), other, runtime("A", provides: "ios")]
        var stopped = simulator("1", bytes: 0)
        stopped.isRunning = false

        let list = ScanResult(items: [stopped], unreadIDs: [other.id])
        let updated = list.updating(shown, on: .ios)
        XCTAssertEqual(updated.map(\.id), [running.id, other.id, shown[3].id], "the second one is gone")
        XCTAssertEqual(updated.map(\.isRunning), [false, true, false], "nobody knows about the third one")
        XCTAssertEqual(updated.map(\.bytes), shown.filter { $0.id != shown[1].id }.map(\.bytes))
        XCTAssertEqual(ScanResult().updating(shown, on: .android).count, 4, "not about these")
    }

    // MARK: - What deleting gives back

    @discardableResult
    private func fill(_ file: URL, bytes: Int = 400_000) throws -> URL {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: file)
        // Nothing has a place on the disk until it is written out.
        let handle = try FileHandle(forWritingTo: file)
        try handle.synchronize()
        try handle.close()
        return file
    }

    private func clone(_ file: URL, to copy: URL) throws {
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard clonefile(file.path, copy.path, 0) == 0 else { throw XCTSkip("this disk has no clones") }
    }

    func testSpaceAnotherCopyUsesIsNotFreed() throws {
        let root = try temporaryFolder()
        let device = root.appendingPathComponent("device")
        func removal() throws -> DiskUsage.Removal { try XCTUnwrap(DiskUsage.removal(of: [device.path])) }

        try fill(device.appendingPathComponent("own"))
        XCTAssertEqual(try removal().staysShared, 0)
        let before = try removal().frees
        XCTAssertGreaterThanOrEqual(before, 400_000)

        let shared = try fill(device.appendingPathComponent("shared"))
        try clone(shared, to: root.appendingPathComponent("test copy/shared"))
        XCTAssertEqual(Double(try removal().frees), Double(before), accuracy: 10_000)
        XCTAssertGreaterThanOrEqual(try removal().staysShared, 400_000)
        XCTAssertGreaterThanOrEqual(DiskUsage.treeSize(atPath: device.path), 800_000, "its size is still its size")

        // What is changed afterwards is its own.
        let handle = try FileHandle(forWritingTo: shared)
        try handle.write(contentsOf: Data(repeating: 1, count: 200_000))
        try handle.synchronize()
        try handle.close()
        let edited = try removal()
        XCTAssertEqual(Double(edited.frees - before), 200_000, accuracy: 20_000)
        XCTAssertEqual(Double(edited.staysShared), 200_000, accuracy: 20_000)
    }

    func testAFileWithSeveralNamesIsOnlyFreedWithTheLastOne() throws {
        let root = try temporaryFolder()
        let file = try fill(root.appendingPathComponent("a/x"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("b"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("b/x"))
        let folders = ["a", "b"].map { root.appendingPathComponent($0).path }

        let one = try XCTUnwrap(DiskUsage.removal(of: [folders[0]]))
        XCTAssertLessThan(one.frees, 10_000)
        XCTAssertGreaterThanOrEqual(one.staysShared, 400_000)
        let both = try XCTUnwrap(DiskUsage.removal(of: folders))
        XCTAssertGreaterThanOrEqual(both.frees, 400_000)
        XCTAssertLessThan(both.frees, 500_000)
        XCTAssertEqual(both.staysShared, 0)
    }

    /// macOS says that a compressed file has nothing of its own.
    func testACompressedFileIsFreed() throws {
        let root = try temporaryFolder()
        let text = root.appendingPathComponent("text"), packed = root.appendingPathComponent("device/packed")
        try Data((0..<300_000).flatMap { Array("\($0 &* 2_654_435_761)\n".utf8) }).write(to: text)
        XCTAssertTrue(try Shell.run("/usr/bin/ditto", ["--noclone", "--hfsCompression", text.path, packed.path]).ok)
        var info = stat()
        XCTAssertEqual(lstat(packed.path, &info), 0)
        try XCTSkipIf(info.st_flags & UInt32(UF_COMPRESSED) == 0, "it was not compressed")

        let alone = try XCTUnwrap(DiskUsage.removal(of: [packed.path]))
        XCTAssertEqual(alone, DiskUsage.Removal(frees: Int64(info.st_blocks) * 512, staysShared: 0))
        XCTAssertGreaterThan(alone.frees, 100_000)

        try clone(packed, to: root.appendingPathComponent("copy"))
        XCTAssertEqual(try XCTUnwrap(DiskUsage.removal(of: [packed.path])).frees, 0)
    }

    func testRemovingALinkFreesNothing() throws {
        let root = try temporaryFolder()
        try fill(root.appendingPathComponent("disk/image"))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("disk"))
        XCTAssertEqual(DiskUsage.removal(of: [link.path]), DiskUsage.Removal())
        XCTAssertNil(DiskUsage.removal(of: [root.path + "/nothing here", ""]), "not the current folder")
    }

    func testActionsPromiseWhatTheyFree() throws {
        let root = try temporaryFolder()
        for kind in [ItemKind.simulator, .emulator, .systemImage] {
            let folder = root.appendingPathComponent("\(kind.rawValue).avd")
            let file = try fill(folder.appendingPathComponent("userdata-qemu.img"), bytes: 2_000_000)
            let other = try fill(folder.appendingPathComponent("snapshots/ram.img"), bytes: 3_000_000)
            let item = DiskItem(
                id: "x", name: "x", detail: "", platform: kind == .simulator ? .ios : .android, kind: kind,
                path: folder.path, bytes: 9_000_000_000
            )
            for action in Actions.available(for: item) {
                let expected = action.id.hasSuffix(":snapshots") ? 3_000_000.0 : 5_000_000
                XCTAssertEqual(Double(action.frees), expected, accuracy: 100_000, "\(kind) \(action.title)")
                XCTAssertEqual(action.staysShared, 0)
            }
            try clone(other, to: root.appendingPathComponent("copies/\(kind.rawValue)/ram.img"))
            for action in Actions.available(for: item) {
                let expected = action.id.hasSuffix(":snapshots") ? 0.0 : 2_000_000
                XCTAssertEqual(Double(action.frees), expected, accuracy: 100_000, "\(kind) \(action.title)")
                XCTAssertEqual(Double(action.staysShared), 3_000_000, accuracy: 100_000)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testSharedSpaceIsExplainedWhenItMatters() {
        func note(_ shared: Int64, _ kind: ItemKind = .simulator) -> String? {
            let item = DiskItem(id: "x", name: "x", detail: "", platform: .ios, kind: kind, path: "/x", bytes: 1)
            return Actions.sharedNote(for: CleanupAction(
                id: "x", title: "x", verb: "x", frees: 1, staysShared: shared,
                restore: RestoreCost(summary: "x", approximateMinutes: 1), effect: .removePaths([]), removesItem: true
            ), on: item)
        }
        XCTAssertNil(note(18_000_000))
        XCTAssertEqual(
            note(6_490_000_000),
            "6.5 GB looks shared with other copies, such as the ones Xcode makes for tests. "
                + "That only comes back once those are gone too."
        )
        XCTAssertEqual(note(6_490_000_000, .emulator)?.contains("Xcode"), false)
    }

    // MARK: - The size of a simulator

    /// simctl says 5 bytes, as in `oneDevice`, or whatever `reported` is.
    private func simulatorOnDisk(_ data: URL, reported: Int64, logs: Int64 = 0) throws -> DiskItem {
        let list = #"{"devices":{"\#(runtimeKey)":[{"udid":"U","name":"iPhone 18","state":"Shutdown","#
            + #""dataPath":"\#(data.path)","dataPathSize":\#(reported),"logPathSize":\#(logs)}]}}"#
        return try XCTUnwrap(fakeSimctl(devices: list, runtimes: oneRuntime).scan().items.first { $0.kind == .simulator })
    }

    func testASimulatorIsAsBigAsItsBreakdown() throws {
        let data = try temporaryFolder()
        try fill(data.appendingPathComponent("Containers/app"), bytes: 3_000_000)
        try fill(data.appendingPathComponent("var/system"), bytes: 2_000_000)
        let item = try simulatorOnDisk(data, reported: 4_000_000, logs: 1_500_000)

        let breakdown = DiskUsage.breakdown(of: item)
        XCTAssertEqual(breakdown.map(\.name), ["Installed apps and their data", "System data", "Logs"])
        XCTAssertEqual(item.bytes, breakdown.reduce(0) { $0 + $1.bytes })
        XCTAssertEqual(item.logBytes, 1_500_000)
        XCTAssertGreaterThanOrEqual(item.bytes, 6_500_000)
        XCTAssertEqual(item.historyBytes, 5_500_000, "what simctl says, as in every earlier row")
    }

    func testAFolderThatCannotBeReadKeepsTheSizeSimctlGives() throws {
        let item = try simulatorOnDisk(temporaryFolder().appendingPathComponent("gone"), reported: 4_000_000, logs: 7)
        XCTAssertEqual(item.bytes, 4_000_007)
        XCTAssertEqual(item.historyBytes, 4_000_007)
    }

    func testMeasuringSimulatorsDoesNotLookLikeGrowth() throws {
        let store = HistoryStore(directory: try temporaryFolder()), day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_800_000_000), now = start.addingTimeInterval(5 * day)
        var item = simulator("1", bytes: 1_800_000_000)
        store.record([item], at: start)
        item.bytes = 2_200_000_000
        item.notInHistory = 300_000_000
        let rows = store.record([item], at: now)

        XCTAssertEqual(HistoryStore.growth(for: item.id, in: rows, days: 30, now: now)?.bytes, 100_000_000)
        XCTAssertEqual(HistoryStore.netChange(in: rows, days: 30, now: now)?.bytes, 100_000_000)
        let points = HistoryStore.points(
            for: item.id, in: rows, days: 30, maximumPoints: 60, adding: item.notInHistory, now: now
        )
        XCTAssertEqual(points.map(\.bytes), [2_100_000_000, 2_200_000_000], "the line ends at the size shown")
    }

    func testTreesMeasuredTogetherKeepTheirOrder() throws {
        let root = try temporaryFolder()
        let folders = try (1...12).map { number -> String in
            try fill(root.appendingPathComponent("\(number)/f"), bytes: number * 20_000)
            return root.appendingPathComponent("\(number)").path
        }
        XCTAssertEqual(DiskUsage.treeSizes(atPaths: folders), folders.map { DiskUsage.treeSize(atPath: $0) })
        XCTAssertEqual(DiskUsage.treeSizes(atPaths: [""]), [0], "not the current folder")
        XCTAssertEqual(DiskUsage.treeSizes(atPaths: []), [])
    }

    /// Deleting has to be asked for in so many words, every single time.
    func testNothingIsDeletedUnlessToldTo() throws {
        let folder = try temporaryFolder()
        let item = DiskItem(
            id: "sysimg:x", name: "x", detail: "", platform: .android, kind: .systemImage, path: folder.path, bytes: 1
        )
        let delete = try XCTUnwrap(Actions.available(for: item).first)
        XCTAssertTrue(try Actions.perform(delete, on: item, in: [item]).hasPrefix("DRY RUN: "))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeltaCarriesASign() {
        XCTAssertTrue(Format.delta(6_000_000_000).hasPrefix("+"))
        XCTAssertTrue(Format.delta(-6_000_000_000).hasPrefix("-"))
        XCTAssertEqual(Format.delta(0), "no change")
    }

    /// simctl leaves the logs where they are, whether it erases or deletes.
    func testNoActionClaimsBackLogBytes() {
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
        XCTAssertEqual(actions.first { $0.id.hasSuffix(":delete") }?.frees, 10_000_000_000)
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
            try Actions.perform(erase, on: item, in: [item]),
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
        XCTAssertThrowsError(try Actions.perform(erase, on: item, in: [item]))
    }

    /// The panel decides where to navigate afterwards from `removesItem`.
    /// Erasing a simulator destroys its data; the device survives it.
    func testOnlyDeletionRemovesTheItem() {
        let simulator = DiskItem(
            id: "sim:ABC-123", name: "iPhone 16 Pro", detail: "iOS 18.4",
            platform: .ios, kind: .simulator, path: "/tmp/does-not-exist", bytes: 1
        )
        let actions = Actions.available(for: simulator)

        let erase = actions.first { $0.id.hasSuffix(":erase") }
        XCTAssertEqual(erase?.removesItem, false)

        let delete = actions.first { $0.id.hasSuffix(":delete") }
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

        XCTAssertFalse(AndroidScanner.isRunning(avdPath: directory.path))
    }

    // MARK: - Names

    /// A runtime made for one device repeats the general one's version, and
    /// used to show up as "iOS 27.2.iPhone19.4".
    func testDeviceSpecificRuntimeKeepsAReadableName() {
        let identifier = "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4"
        XCTAssertEqual(SimctlScanner.prettyRuntimeName(identifier), "iOS 27.2")
        XCTAssertEqual(SimctlScanner.deviceModel(inRuntime: identifier), "iPhone19,4")
        XCTAssertNil(SimctlScanner.deviceModel(inRuntime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2"))
    }

    func testRuntimesNeverShareAName() {
        func label(_ key: String, _ build: String, model: String? = nil) -> SimctlScanner.RuntimeLabel {
            .init(key: key, version: "iOS 27.2", build: build, model: model)
        }
        XCTAssertEqual(
            SimctlScanner.names(for: [label("a", "1A"), label("b", "1B", model: "iPhone19,4")],
                                modelNames: ["iPhone19,4": "iPhone Duo"]),
            ["a": "iOS 27.2", "b": "iOS 27.2 for iPhone Duo"]
        )
        XCTAssertEqual(
            SimctlScanner.names(for: [label("a", "1A"), label("b", "1B")], modelNames: [:]),
            ["a": "iOS 27.2 (1A)", "b": "iOS 27.2 (1B)"]
        )
    }

    func testSystemImageNames() {
        func name(_ api: String, _ tag: String) -> String { AndroidScanner.imageName(apiDirectory: api, tag: tag) }
        XCTAssertEqual(name("android-36", "google_apis"), "Android 16")
        XCTAssertEqual(name("android-36", "google_apis_ps16k"), "Android 16, 16 KB pages")
        XCTAssertEqual(name("android-35", "google_apis_playstore"), "Android 15, Google Play")
        XCTAssertEqual(name("android-36.1", "default"), "Android 16 (API 36.1), AOSP")
        XCTAssertEqual(name("android-99", "google_apis"), "Android API 99")
        XCTAssertEqual(name("android-Baklava", "google_apis"), "Android Baklava preview")
    }

    func testEmulatorUsesTheNameAndroidStudioShows() {
        XCTAssertEqual(AndroidScanner.displayName("Pixel Fold API36", folder: "Pixel_Fold_API36"), "Pixel Fold API36")
        XCTAssertEqual(AndroidScanner.displayName(nil, folder: "Pixel_Tablet"), "Pixel Tablet")
    }

    func testBreakdownGroupsFoldersUnderPlainNames() {
        let folders = [("var", 2_000), ("private", 1_500), ("Containers", 3_000), ("tmp", 10)].map {
            DiskEntry(id: $0.0, name: $0.0, bytes: Int64($0.1) * 1_000)
        }
        let groups = DiskUsage.grouped(folders, kind: .simulator)
        XCTAssertEqual(groups.map(\.name), ["System data", "Installed apps and their data"])
        XCTAssertEqual(groups.first?.bytes, 3_500_000)
        XCTAssertEqual(groups.first?.note, "var, private")
    }

    // MARK: - Dependencies

    private func simulator(
        _ id: String, name: String = "iPhone", bytes: Int64 = 1, runtime: String? = nil,
        isRunning: Bool = false, lastUsed: Date? = nil
    ) -> DiskItem {
        DiskItem(
            id: "sim:" + id, name: name, detail: "", platform: .ios, kind: .simulator,
            path: "/tmp/does-not-exist", bytes: bytes, isRunning: isRunning,
            baseKey: runtime, lastUsed: lastUsed
        )
    }

    private func runtime(_ id: String, provides key: String) -> DiskItem {
        DiskItem(
            id: "runtime:" + id, name: "iOS 27.2", detail: "", platform: .ios, kind: .runtime,
            path: "/tmp/does-not-exist", bytes: 8_000_000_000, baseKey: key
        )
    }

    func testDependentsAreTheDevicesBuiltOnIt() {
        let general = runtime("A", provides: "ios"), duo = runtime("B", provides: "ios-duo")
        let items = [general, duo, simulator("1", runtime: "ios"), simulator("2", runtime: "ios-duo"), simulator("3")]
        XCTAssertEqual(Inventory.dependents(of: general, in: items).map(\.id), ["sim:1"])
        XCTAssertEqual(Inventory.base(of: items[3], in: items)?.id, "runtime:B")
        XCTAssertNil(Inventory.base(of: items[4], in: items))
        XCTAssertFalse(Inventory.hasAlternative(to: general, in: items))
    }

    /// A runtime is never "running" itself, which is how deleting one from
    /// under a booted simulator used to pass every check.
    func testARuntimeCannotBeDeletedUnderARunningSimulator() throws {
        let base = runtime("A", provides: "ios")
        let items = [base, simulator("1", name: "iPhone 18 Pro", runtime: "ios", isRunning: true)]
        let delete = try XCTUnwrap(Actions.available(for: base).first)
        XCTAssertThrowsError(try Actions.perform(delete, on: base, in: items)) {
            XCTAssertEqual($0.localizedDescription, "iPhone 18 Pro is running. Quit it first.")
        }
    }

    func testASystemImageCannotBeDeletedUnderARunningEmulator() throws {
        let key = "system-images/android-36/google_apis/arm64-v8a"
        let image = DiskItem(
            id: "sysimg:" + key, name: "Android 16", detail: "", platform: .android, kind: .systemImage,
            path: "/tmp/does-not-exist", bytes: 1, baseKey: key
        )
        let emulator = DiskItem(
            id: "avd:Pixel", name: "Pixel", detail: "", platform: .android, kind: .emulator,
            path: "/tmp/does-not-exist", bytes: 1, isRunning: true, baseKey: key
        )
        let delete = try XCTUnwrap(Actions.available(for: image).first)
        XCTAssertThrowsError(try Actions.perform(delete, on: image, in: [image, emulator]))
        XCTAssertNoThrow(try Actions.perform(delete, on: image, in: [image]))
    }

    /// Erasing one simulator has nothing to do with the others on its runtime.
    func testOnlyDeletingABaseIsBlockedByOtherDevices() throws {
        let idle = simulator("1", runtime: "ios"), busy = simulator("2", runtime: "ios", isRunning: true)
        let erase = try XCTUnwrap(Actions.available(for: idle).first)
        XCTAssertNoThrow(try Actions.perform(erase, on: idle, in: [idle, busy, runtime("A", provides: "ios")]))
    }

    func testRehearsalListsTheShutdownFirst() throws {
        let device = simulator("ABC", isRunning: true)
        let erase = try XCTUnwrap(Actions.available(for: device).first)
        XCTAssertEqual(
            Actions.rehearse(erase, on: device, in: [device]),
            "/usr/bin/xcrun simctl shutdown ABC\n/usr/bin/xcrun simctl erase ABC"
        )
    }

    func testSuggestsARuntimeOnlyIdleEmptySimulatorsUse() {
        let now = Date()
        func suggested(_ devices: [DiskItem]) -> [String] {
            Inventory.suggestions(in: [runtime("A", provides: "ios")] + devices, now: now).map(\.id)
        }
        let old = now.addingTimeInterval(-28 * 86_400), recent = now.addingTimeInterval(-86_400)

        XCTAssertEqual(suggested([simulator("1", runtime: "ios", lastUsed: old), simulator("2", runtime: "ios")]), ["runtime:A"])
        XCTAssertEqual(suggested([simulator("1", runtime: "ios", lastUsed: recent)]), [], "erased, but still in use")
        XCTAssertEqual(suggested([simulator("1", bytes: 900_000_000, runtime: "ios")]), [], "it holds data")
        XCTAssertEqual(suggested([simulator("1", runtime: "ios", isRunning: true)]), [])
    }

    /// Xcode creates a new runtime's simulators empty and never opened, which
    /// is also what a forgotten one looks like.
    func testANewDownloadIsNotSuggested() {
        let now = Date()
        func row(_ daysAgo: Double, _ ids: String...) -> Snapshot {
            Snapshot(
                takenAt: now.addingTimeInterval(-daysAgo * 86_400),
                sizes: Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) })
            )
        }
        var base = runtime("A", provides: "ios")
        let neverOpened = simulator("1", runtime: "ios")
        func suggested(_ history: [Snapshot], _ devices: [DiskItem]) -> [String] {
            Inventory.suggestions(in: [base] + devices, history: history, now: now).map(\.id)
        }

        XCTAssertEqual(suggested([], [neverOpened]), [], "nothing shows how long it has been here")
        XCTAssertEqual(suggested([row(40, "x"), row(2, "x", "runtime:A")], [neverOpened]), [])
        XCTAssertEqual(suggested([row(20, "runtime:A"), row(0, "runtime:A")], [neverOpened]), ["runtime:A"])

        base.lastUsed = now
        XCTAssertEqual(suggested([row(20, "runtime:A")], [neverOpened]), [], "used a moment ago")

        base.lastUsed = nil
        base.isOrphan = true
        XCTAssertEqual(suggested([row(40, "x"), row(2, "x", "runtime:A")], []), [], "arrived two days ago")
        XCTAssertEqual(suggested([row(2, "runtime:A")], []), ["runtime:A"], "here before the history began")
        XCTAssertEqual(
            suggested([row(40, "runtime:A"), row(30, "x"), row(2, "x", "runtime:A")], []), [], "gone and downloaded again"
        )

        // What was there when the history began can still be brand new.
        base.addedAt = now.addingTimeInterval(-3_600)
        XCTAssertEqual(suggested([row(0, "runtime:A")], []), [], "downloaded within the hour of the first scan")
        XCTAssertEqual(suggested([row(20, "runtime:A")], []), ["runtime:A"], "an update renews the date on disk")
        base.addedAt = now.addingTimeInterval(-90 * 86_400)
        XCTAssertEqual(suggested([row(0, "runtime:A")], []), ["runtime:A"])
        base.isOrphan = false
        XCTAssertEqual(suggested([row(0, "runtime:A")], [neverOpened]), ["runtime:A"])
    }

    /// simctl lists runtimes that cannot run anything, and ones it is still
    /// deleting. Neither keeps a simulator going.
    func testOnlyAReadyRuntimeIsAnAlternative() {
        let good = runtime("A", provides: "ios")
        var other = runtime("B", provides: "ios")
        for (state, counts) in [("Ready", true), ("Unusable", false), ("Deleting", false)] {
            other.state = state
            XCTAssertEqual(Inventory.hasAlternative(to: good, in: [good, other]), counts, state)
        }
        XCTAssertEqual(Inventory.usage(of: other, in: [other]), "Being deleted")
        XCTAssertTrue(Actions.offered(for: other).isEmpty)
        other.isOrphan = true
        XCTAssertTrue(Inventory.suggestions(in: [other]).isEmpty)
    }

    // MARK: - When something cannot be read

    /// Stands in for xcrun. An answer of nil makes that command fail.
    private func fakeSimctl(devices: String?, runtimes: String?, hasDevicesFolder: Bool = true) throws -> SimctlScanner {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simctl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try devices?.write(to: folder.appendingPathComponent("list"), atomically: true, encoding: .utf8)
        try runtimes?.write(to: folder.appendingPathComponent("runtime"), atomically: true, encoding: .utf8)

        let script = folder.appendingPathComponent("xcrun")
        try "#!/bin/sh\nexec /bin/cat \"\(folder.path)/$2\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        var scanner = SimctlScanner()
        scanner.xcrun = script.path
        scanner.devicesFolder = hasDevicesFolder ? folder.path : folder.appendingPathComponent("none").path
        return scanner
    }

    private let runtimeKey = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
    private var oneRuntime: String {
        #"{"R":{"runtimeIdentifier":"\#(runtimeKey)","version":"27.2","build":"24B1","state":"Ready","sizeBytes":8000}}"#
    }
    private func oneDevice(_ fields: String) -> String {
        #"{"devices":{"\#(runtimeKey)":[{"udid":"U","name":"iPhone 18","dataPathSize":5,\#(fields)}]}}"#
    }

    func testAnUnreadableDeviceListDoesNotMakeRuntimesUnused() throws {
        let result = try fakeSimctl(devices: nil, runtimes: oneRuntime).scan()
        XCTAssertEqual(result.unread, [.simulator])

        let base = try XCTUnwrap(result.items.first)
        XCTAssertFalse(base.isOrphan)
        XCTAssertEqual(Inventory.usage(of: base, in: result.items), "Could not check what uses it")
        XCTAssertTrue(Inventory.suggestions(in: result.items).isEmpty)
        XCTAssertTrue(Actions.offered(for: base).isEmpty)
        let delete = try XCTUnwrap(Actions.available(for: base).first)
        XCTAssertThrowsError(try Actions.perform(delete, on: base, in: result.items))
    }

    func testNoXcodeIsNotAFailure() throws {
        let absent = try fakeSimctl(devices: nil, runtimes: nil, hasDevicesFolder: false).scan()
        XCTAssertTrue(absent.unread.isEmpty)
        let broken = try fakeSimctl(devices: nil, runtimes: nil).scan()
        XCTAssertEqual(broken.unread, [.simulator, .runtime])
    }

    func testWhatCouldNotBeReadIsFilledInFromBefore() {
        var unused = runtime("A", provides: "ios")
        unused.isOrphan = true
        let before = [unused, simulator("1", bytes: 7)]
        let filled = ScanResult(items: [simulator("1", bytes: 9)], unread: [.runtime]).filled(from: before)

        XCTAssertEqual(filled.map(\.id), ["runtime:A", "sim:1"])
        XCTAssertEqual(filled.last?.bytes, 9, "what was read wins")
        XCTAssertFalse(filled[0].isOrphan)
        XCTAssertFalse(filled[0].isUsageKnown)
    }

    /// Selecting an older Xcode makes simulators "unavailable" while their
    /// runtime is still there. Both work again after switching back.
    func testAnUnavailableSimulatorKeepsItsRuntime() throws {
        let unavailable = oneDevice(#""isAvailable":false,"availabilityError":"not supported by this Xcode""#)
        let kept = try fakeSimctl(devices: unavailable, runtimes: oneRuntime).scan().items
        let device = try XCTUnwrap(kept.first { $0.kind == .simulator })
        XCTAssertFalse(device.isOrphan)
        XCTAssertEqual(device.detail, "iOS 27.2, unavailable: not supported by this Xcode")
        XCTAssertEqual(kept.first { $0.kind == .runtime }.map { Inventory.dependents(of: $0, in: kept).count }, 1)
        XCTAssertTrue(Inventory.suggestions(in: kept).isEmpty)

        let gone = try fakeSimctl(devices: unavailable, runtimes: "{}").scan().items
        XCTAssertEqual(gone.map(\.detail), ["Runtime removed"])
        XCTAssertEqual(gone.map(\.isOrphan), [true])
    }

    func testTheLastCheckSeesASimulatorTheScanDidNot() throws {
        let base = runtime("R", provides: runtimeKey)
        let delete = try XCTUnwrap(Actions.available(for: base).first)
        let booted = try fakeSimctl(devices: oneDevice(#""state":"Booted""#), runtimes: nil)

        let current = try DeviceControl.refreshed([base], for: .ios, simctl: booted)
        XCTAssertThrowsError(try Actions.perform(delete, on: base, in: current)) {
            XCTAssertEqual($0.localizedDescription, "iPhone 18 is running. Quit it first.")
        }
    }

    func testTheLastCheckRefusesWithoutAnAnswer() throws {
        let broken = try fakeSimctl(devices: nil, runtimes: nil)
        XCTAssertThrowsError(try DeviceControl.refreshed([simulator("1")], for: .ios, simctl: broken))
        let nowhere = AndroidScanner(avdHome: "/tmp/does-not-exist", sdkHome: "/tmp/does-not-exist")
        XCTAssertThrowsError(try DeviceControl.refreshed([], for: .android, android: nowhere))
    }

    /// The confirmation said that nothing uses it. A device that does since
    /// then is one nobody agreed to break, running or not.
    func testTheLastCheckRefusesADeviceTheConfirmationDidNotName() throws {
        let base = runtime("R", provides: runtimeKey)
        let delete = try XCTUnwrap(Actions.available(for: base).first)
        let simctl = try fakeSimctl(devices: oneDevice(#""state":"Shutdown""#), runtimes: nil)

        XCTAssertThrowsError(try Actions.performConfirmed(delete, on: base, shown: [base], simctl: simctl)) {
            XCTAssertEqual($0.localizedDescription, "iOS 27.2 is now needed by iPhone 18. Nothing was changed.")
        }
        // One that was named, and one that has gone since.
        let shown = [base, simulator("U", runtime: runtimeKey), simulator("Gone", runtime: runtimeKey)]
        do {
            let text = try Actions.performConfirmed(delete, on: base, shown: shown, simctl: simctl)
            XCTAssertTrue(text.hasPrefix("DRY RUN: "))
        } catch {
            XCTAssertEqual(error.localizedDescription, "Xcode is running. Quit it first.", "these tests may run from it")
        }
    }

    /// Someone else may have deleted it since the scan. Claiming to have freed
    /// that space would be wrong, and so would calling it a failure.
    func testWhatIsAlreadyGoneIsNotCalledFreed() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7")
        let shown = android.scanner.scan().items
        let emulator = try XCTUnwrap(shown.first { $0.kind == .emulator })
        let image = try XCTUnwrap(shown.first { $0.kind == .systemImage })
        func run(_ suffix: String, on item: DiskItem) throws -> String {
            let action = try XCTUnwrap(Actions.available(for: item).first { $0.id.hasSuffix(suffix) })
            return try Actions.performConfirmed(action, on: item, shown: shown, android: android.scanner, dryRun: false)
        }

        XCTAssertTrue(try run(":wipe", on: emulator).hasPrefix("Wipe data: Pixel 7. Freed about "))
        XCTAssertEqual(try run(":wipe", on: emulator), "Wipe data: Pixel 7. Already gone, so nothing was freed.")

        // Only the .ini is left, and that goes too.
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(try run(":delete", on: emulator), "Delete the emulator: Pixel 7. Already gone, so nothing was freed.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: android.home.appendingPathComponent("Pixel_7.ini").path))

        XCTAssertTrue(try run(":delete", on: image).hasPrefix("Delete the system image: Android 16. Freed about "))
        XCTAssertEqual(try run(":delete", on: image), "Delete the system image: Android 16. Already gone, so nothing was freed.")

        // simctl answers, and does not list it any more. Nothing is run then.
        let old = simulator("Gone", name: "iPhone 17")
        let simctl = try fakeSimctl(devices: oneDevice(#""state":"Shutdown""#), runtimes: nil)
        for action in Actions.available(for: old) {
            XCTAssertEqual(
                try Actions.performConfirmed(action, on: old, shown: [old], simctl: simctl, dryRun: false),
                "\(action.title): iPhone 17. Already gone, so nothing was freed."
            )
        }
    }

    // MARK: - Commands that take too long

    private func script(_ text: String, in folder: URL) throws -> String {
        let file = folder.appendingPathComponent("script-\(UUID().uuidString.prefix(6))")
        try "#!/bin/sh\n\(text)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func testACommandThatOnlyReadsIsEndedWhenItHangs() throws {
        let folder = try temporaryFolder()
        let pid = folder.appendingPathComponent("pid")
        // One that goes when asked, and one that does not listen.
        for hang in ["exec sleep 30", "trap '' TERM; while :; do sleep 0.2; done"] {
            let command = try script("echo $$ > '\(pid.path)'; \(hang)", in: folder)
            let start = Date()
            XCTAssertThrowsError(try Shell.run(command, [], limit: .stop(after: 0.5))) {
                XCTAssertTrue($0 is Shell.TookTooLong)
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 10, hang)

            let number = try XCTUnwrap(Int32(String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            let deadline = Date().addingTimeInterval(5)
            while kill(number, 0) == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            XCTAssertNotEqual(kill(number, 0), 0, "still running: " + hang)
        }
    }

    /// Interrupting an erase halfway would be worse than waiting for it. It
    /// also has to be able to go on writing, or it would hang after all.
    func testACommandThatChangesSomethingIsNeverEnded() throws {
        let folder = try temporaryFolder()
        let done = folder.appendingPathComponent("done")
        let command = try script("sleep 1; head -c 300000 /dev/zero; touch '\(done.path)'", in: folder)
        for limit in [Shell.Limit.leave(after: 0.3), nil] {
            try? FileManager.default.removeItem(at: done)
            if let limit {
                XCTAssertThrowsError(try Shell.run(command, [], limit: limit)) {
                    XCTAssertTrue($0.localizedDescription.contains("It was not interrupted and may still finish."))
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: done.path))
            } else {
                XCTAssertEqual(try Shell.run(command, []).stdout.utf8.count, 300_000, "in time, nothing is lost")
            }
            let deadline = Date().addingTimeInterval(10)
            while !FileManager.default.fileExists(atPath: done.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: done.path))
        }
    }

    /// The command itself is gone, but what it started holds on to its output.
    func testOutputThatNeverEndsIsNotWaitedFor() throws {
        let command = try script("sleep 4 & echo half", in: temporaryFolder())
        let start = Date()
        XCTAssertThrowsError(try Shell.run(command, [], limit: .stop(after: 0.5)))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.5)
        XCTAssertEqual(try Shell.run(command, [], limit: .stop(after: 20)).stdout, "half\n")
    }

    func testAScanEndsWhenSimctlHangs() throws {
        let folder = try temporaryFolder()
        let calls = folder.appendingPathComponent("calls")
        var simctl = SimctlScanner()
        simctl.xcrun = try script("echo \"$*\" >> '\(calls.path)'; exec sleep 30", in: folder)
        simctl.devicesFolder = folder.path
        simctl.patience = 0.5
        let result = simctl.scan()
        XCTAssertEqual(result.unread, [.simulator, .runtime])
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertEqual(
            try String(contentsOf: calls, encoding: .utf8),
            "simctl runtime list --json\nsimctl list devices --json\n", "the short flag is not tried as well"
        )
        XCTAssertThrowsError(try DeviceControl.refreshed([], for: .ios, simctl: simctl))
    }

    func testAFrozenEmulatorDoesNotHideTheOthers() throws {
        let adb = try script("""
            case "$*" in
            devices) printf 'List of devices attached\\nemulator-5554\\tdevice\\nemulator-5556\\tdevice\\n' ;;
            *5554*) exec sleep 30 ;;
            *) printf 'Pixel_7\\nOK\\n' ;;
            esac
            """, in: temporaryFolder())
        XCTAssertEqual(try DeviceControl.serial(ofEmulatorNamed: "Pixel_7", adb: adb, patience: 0.5), "emulator-5556")
        XCTAssertNil(try DeviceControl.serial(ofEmulatorNamed: "Other", adb: adb, patience: 0.5))
    }

    func testARuntimeThatCannotBeDeletedIsNotOffered() throws {
        for (flag, isDeletable) in [("", true), (#""deletable":true,"#, true), (#""deletable":false,"#, false)] {
            let runtimes = oneRuntime.replacingOccurrences(of: #"{"R":{"#, with: #"{"R":{"# + flag)
            let items = try fakeSimctl(devices: #"{"devices":{}}"#, runtimes: runtimes).scan().items
            let base = try XCTUnwrap(items.first)
            XCTAssertTrue(base.isOrphan)
            XCTAssertEqual(Actions.offered(for: base).isEmpty, !isDeletable, flag)
            XCTAssertEqual(Inventory.suggestions(in: items).isEmpty, !isDeletable, flag)
        }
    }

    /// Not being able to ask is not the same as "not running".
    func testAFailedProcessCheckIsNotANo() throws {
        let file = try temporaryFolder().appendingPathComponent("file")
        try Data([1]).write(to: file)
        let process = try hold(file)
        XCTAssertEqual(Shell.isProcessRunning("sleep"), true)
        process.terminate()
        XCTAssertEqual(Shell.isProcessRunning("silt-\(UUID().uuidString.prefix(6))"), false)
        XCTAssertNil(Shell.isProcessRunning("sleep", pgrep: "/tmp/does-not-exist"))
        XCTAssertNil(Shell.isProcessRunning("(", pgrep: "/usr/bin/pgrep"), "it does not understand the question")
    }

    func testTheLastCheckSeesAnEmulatorThatNeedsTheImage() throws {
        let android = try AndroidFolders(temporaryFolder())
        let shown = android.scanner.scan().items
        let image = try XCTUnwrap(shown.first)
        XCTAssertEqual(Inventory.usage(of: image, in: shown), "Not used by anything")
        let delete = try XCTUnwrap(Actions.available(for: image).first)
        func attempt() throws {
            try Actions.performConfirmed(delete, on: image, shown: shown, android: android.scanner, dryRun: false)
        }

        let config = try android.add("Pixel_7").appendingPathComponent("config.ini")
        XCTAssertThrowsError(try attempt()) {
            XCTAssertEqual($0.localizedDescription, "Android 16 is now needed by Pixel 7. Nothing was changed.")
        }
        // It does not say what it runs on, so it might be this.
        try android.write("", config)
        XCTAssertThrowsError(try attempt()) {
            XCTAssertEqual(
                $0.localizedDescription, "Could not read what Pixel 7 runs on. It might be this. Nothing was changed."
            )
        }
        // It is on a disk that is not connected.
        try android.write("path=/Volumes/No Such Disk/A.avd\n", android.home.appendingPathComponent("Pixel_7.ini"))
        try FileManager.default.removeItem(at: config.deletingLastPathComponent())
        XCTAssertThrowsError(try attempt())
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))

        try FileManager.default.removeItem(at: android.home.appendingPathComponent("Pixel_7.ini"))
        XCTAssertNoThrow(try attempt())
        XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
    }

    /// Someone may have closed it in the meantime. That is what was asked for,
    /// so it is not a failure.
    func testQuittingADeviceThatIsAlreadyClosed() throws {
        let device = simulator("U", name: "iPhone 18", isRunning: true)
        let shutDown = try fakeSimctl(devices: oneDevice(#""state":"Shutdown""#), runtimes: nil)
        XCTAssertEqual(
            try DeviceControl.stop(device, dryRun: false, simctl: shutDown), "iPhone 18 was already shut down"
        )
        for answer in [oneDevice(#""state":"Booted""#), nil] {
            let simctl = try fakeSimctl(devices: answer, runtimes: nil)
            XCTAssertThrowsError(try DeviceControl.stop(device, dryRun: false, simctl: simctl))
        }

        let android = try AndroidFolders(temporaryFolder())
        try android.add("Pixel_7")
        let emulator = try XCTUnwrap(android.emulators().first)
        XCTAssertEqual(
            try DeviceControl.stopEmulator(emulator, dryRun: false, adb: nil), "Pixel 7 was already shut down"
        )
    }

    /// Its files are open, so the lock files are not left over from a crash
    /// and nobody should be told to remove them.
    func testAnEmulatorAdbCannotSeeIsNotCalledCrashed() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7", files: ["userdata-qemu.img", "multiinstance.lock"])
        let adb = android.root.appendingPathComponent("adb")
        try android.write("#!/bin/sh\necho 'List of devices attached'\n", adb)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)

        let process = try hold(folder.appendingPathComponent("userdata-qemu.img"))
        let emulator = try XCTUnwrap(android.emulators().first)
        XCTAssertTrue(emulator.isRunning)
        XCTAssertThrowsError(try DeviceControl.stopEmulator(emulator, dryRun: false, adb: adb.path)) {
            XCTAssertEqual(
                $0.localizedDescription,
                "adb does not see Pixel 7, so Silt cannot quit it. Close it in its own window, then try again."
            )
        }
        process.terminate()
    }

    /// An app opened from Finder does not see an ANDROID_AVD_HOME that is set
    /// in a shell, so "no emulators here" proves nothing about the images.
    func testImagesWithoutAnEmulatorFolderAreNotCalledUnused() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("android-\(UUID().uuidString)")
        addTeardownBlock { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("sdk/system-images/android-36/google_apis/arm64-v8a")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        func scan(_ sdk: String) -> ScanResult {
            AndroidScanner(avdHome: root.appendingPathComponent("avd").path, sdkHome: root.appendingPathComponent(sdk).path).scan()
        }
        XCTAssertEqual(scan("sdk").unread, [.emulator])
        XCTAssertEqual(scan("sdk").items.map(\.isOrphan), [false])
        XCTAssertEqual(scan("sdk").items.map(\.isUsageKnown), [false])
        XCTAssertTrue(scan("none").unread.isEmpty, "no Android on this Mac at all")

        try files.createDirectory(at: root.appendingPathComponent("avd"), withIntermediateDirectories: true)
        XCTAssertEqual(scan("sdk").items.map(\.isOrphan), [true])
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("silt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock {
            _ = try? Shell.run("/bin/chmod", ["-R", "u+rwX", folder.path])
            try? FileManager.default.removeItem(at: folder)
        }
        return folder.resolvingSymlinksInPath()
    }

    /// A harmless process that has a file open, the way an emulator would.
    private func hold(_ file: URL, for seconds: Int = 60) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["\(seconds)"]
        process.standardInput = try FileHandle(forReadingFrom: file)
        try process.run()
        addTeardownBlock { if process.isRunning { process.terminate() } }
        return process
    }

    func testAnImageWithAnOpenFileIsInUse() throws {
        let folder = try temporaryFolder().appendingPathComponent("image")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("system.img")
        try Data([1]).write(to: file)

        // Neither Silt measuring it nor a terminal sitting in it is an emulator.
        let own = try FileHandle(forReadingFrom: file)
        let terminal = Process()
        terminal.executableURL = URL(fileURLWithPath: "/bin/sleep")
        terminal.arguments = ["60"]
        terminal.currentDirectoryURL = folder
        try terminal.run()
        defer { terminal.terminate() }
        XCTAssertEqual(AndroidScanner.isInUse(folder: folder.path), false)
        try own.close()

        // For real, on the temporary folder made above.
        let emulator = try hold(file)
        XCTAssertEqual(AndroidScanner.isInUse(folder: folder.path), true)
        let image = DiskItem(
            id: "sysimg:x", name: "Android 16", detail: "", platform: .android, kind: .systemImage,
            path: folder.path, bytes: 1
        )
        let delete = try XCTUnwrap(Actions.available(for: image).first)
        XCTAssertThrowsError(try Actions.perform(delete, on: image, in: [image], dryRun: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        emulator.terminate()
        emulator.waitUntilExit()
        XCTAssertNoThrow(try Actions.perform(delete, on: image, in: [image], dryRun: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// lsof says the same about a folder it cannot look into as about one that
    /// nobody uses.
    func testAFolderThatCannotBeReadIsNotCalledUnused() throws {
        let folder = try temporaryFolder()
        let inner = folder.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: inner.path)
        XCTAssertNil(AndroidScanner.isInUse(folder: folder.path))
        XCTAssertNil(AndroidScanner.isInUse(folder: "/Volumes/No Such Disk/image"))
        XCTAssertEqual(AndroidScanner.isInUse(folder: folder.path + "/gone"), false)
    }

    /// It is the last thing that stands between a running emulator and its
    /// files, and a failure looks just like "nobody uses it".
    func testAFailedOpenFilesCheckIsNotANo() throws {
        let folder = try temporaryFolder()
        func answer(_ text: String) throws -> Bool? {
            AndroidScanner.isInUse(folder: folder.path, lsof: try script(text, in: folder))
        }
        XCTAssertEqual(try answer("exit 1"), false, "what lsof does when it finds nothing")
        XCTAssertNil(try answer("echo 'lsof: no memory' >&2; exit 1"))
        XCTAssertNil(try answer("exit 2"))
        XCTAssertNil(try answer("kill -9 $$"))
        XCTAssertNil(try answer("kill -HUP $$"), "signal 1 is not exit status 1")
        XCTAssertNil(AndroidScanner.isInUse(folder: folder.path, lsof: "/tmp/does-not-exist"))
        XCTAssertEqual(try answer("printf 'p1\\nf3\\ntREG\\n'; exit 2"), true, "one open file is enough")
    }

    // MARK: - Finding emulators

    /// An SDK with one system image, and an empty folder for emulators.
    private struct AndroidFolders {
        static let image = "system-images/android-36/google_apis/arm64-v8a"
        let root: URL
        var home: URL { root.appendingPathComponent("avd") }
        var scanner: AndroidScanner {
            AndroidScanner(avdHome: home.path, sdkHome: root.appendingPathComponent("sdk").path)
        }

        init(_ root: URL) throws {
            self.root = root
            for folder in ["avd", "sdk/" + Self.image] {
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(folder), withIntermediateDirectories: true
                )
            }
        }

        /// Made the way avdmanager does: a folder, and an .ini that points to it.
        @discardableResult
        func add(_ name: String, at folder: URL? = nil, files: [String] = ["userdata-qemu.img"]) throws -> URL {
            let folder = folder ?? home.appendingPathComponent(name + ".avd")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write("image.sysdir.1=\(Self.image)/\ndisk.dataPartition.size = 6G\n", folder.appendingPathComponent("config.ini"))
            for file in files { try write("data", folder.appendingPathComponent(file)) }
            try write("path=\(folder.path)\n", home.appendingPathComponent(name + ".ini"))
            return folder
        }

        func write(_ text: String, _ file: URL) throws { try Data(text.utf8).write(to: file) }

        func emulators() -> [DiskItem] { scanner.scan().items.filter { $0.kind == .emulator } }
    }

    func testAnEmulatorStoredElsewhereIsFound() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7", at: android.root.appendingPathComponent("disk/My Emulator"))

        let result = android.scanner.scan()
        let emulator = try XCTUnwrap(result.items.first { $0.kind == .emulator })
        XCTAssertEqual(emulator.id, "avd:Pixel_7")
        XCTAssertEqual(emulator.path, folder.path)
        XCTAssertEqual(result.items.first { $0.kind == .systemImage }?.isOrphan, false)

        let ini = android.home.appendingPathComponent("Pixel_7.ini").path
        let delete = try XCTUnwrap(Actions.available(for: emulator).last)
        XCTAssertEqual(delete.effect.shellDescription, "rm -rf '\(folder.path)' \(ini)")
        try Actions.perform(delete, on: emulator, in: result.items, dryRun: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ini))
        XCTAssertEqual(android.scanner.scan().items.map(\.isOrphan), [true])
    }

    /// The date is what tells an emulator from an earlier one by that name.
    /// Wiping it must not look like making a new one.
    func testAnEmulatorKnowsWhenItWasMade() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7")
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.creationDate: made], ofItemAtPath: folder.path)
        XCTAssertEqual(android.emulators().first?.addedAt, made)

        let items = android.scanner.scan().items
        let emulator = try XCTUnwrap(items.first { $0.kind == .emulator })
        let wipe = try XCTUnwrap(Actions.available(for: emulator).first { $0.id.hasSuffix(":wipe") })
        try Actions.performConfirmed(wipe, on: emulator, shown: items, android: android.scanner, dryRun: false)
        try android.write("new data", folder.appendingPathComponent("userdata-qemu.img"))
        XCTAssertEqual(android.emulators().first?.addedAt, made, "wiped, but still the same one")

        let before = Date().addingTimeInterval(-5)
        try FileManager.default.removeItem(at: folder)
        try android.add("Pixel_7")
        XCTAssertGreaterThan(try XCTUnwrap(android.emulators().first?.addedAt), before)
    }

    /// Android Studio lets the next emulator have the name of the last one, and
    /// then puts it in the same folder. A confirmation is not about that one.
    func testAnEmulatorMadeAfterTheConfirmationIsLeftAlone() throws {
        let files = ["userdata-qemu.img", "snapshots/new"]
        for action in [":snapshots", ":wipe", ":delete"] {
            for way in ["same folder", "other folder", "over the old one"] {
                let android = try AndroidFolders(temporaryFolder())
                let ini = android.home.appendingPathComponent("Pixel_7.ini")
                var folder = try android.add("Pixel_7")
                try FileManager.default.createDirectory(
                    at: folder.appendingPathComponent("snapshots"), withIntermediateDirectories: true
                )
                let shown = android.scanner.scan().items
                let old = try XCTUnwrap(shown.first { $0.kind == .emulator })
                let confirmed = try XCTUnwrap(Actions.available(for: old).first { $0.id.hasSuffix(action) })

                try FileManager.default.removeItem(at: ini)
                if way == "over the old one" {
                    // What `avdmanager create avd --force` does: the folder is
                    // emptied and used again, so its date stays the same.
                    for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
                        try FileManager.default.removeItem(at: folder.appendingPathComponent(file))
                    }
                } else {
                    try FileManager.default.removeItem(at: folder)
                    if way == "other folder" { folder = android.root.appendingPathComponent("elsewhere/Pixel_7.avd") }
                }
                try FileManager.default.createDirectory(
                    at: folder.appendingPathComponent("snapshots"), withIntermediateDirectories: true
                )
                try android.add("Pixel_7", at: folder, files: files)

                // As the scan before it showed it, and as the scan after it does.
                let rescanned = android.scanner.scan().items
                let new = try XCTUnwrap(rescanned.first { $0.kind == .emulator })
                XCTAssertEqual(new.id, old.id)
                XCTAssertTrue(confirmed.isOutdated(for: new), "\(action), \(way)")
                for (item, items) in [(old, shown), (new, rescanned)] {
                    XCTAssertThrowsError(try Actions.performConfirmed(
                        confirmed, on: item, shown: items, android: android.scanner, dryRun: false
                    ), "\(action), \(way)") {
                        XCTAssertEqual(
                            $0.localizedDescription,
                            "Pixel 7 was replaced by a newer emulator with the same name. Nothing was changed."
                        )
                    }
                }
                for file in files.map(folder.appendingPathComponent) + [ini] {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(action), \(way): \(file.path)")
                }

                // Asked about the new one, it does what it says.
                let again = try XCTUnwrap(Actions.available(for: new).first { $0.id.hasSuffix(action) })
                try Actions.performConfirmed(again, on: new, shown: rescanned, android: android.scanner, dryRun: false)
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("snapshots/new").path))
            }
        }
    }

    /// Its folder cannot be reached, so it is not listed. Its .ini is still not
    /// the one that was going to be deleted.
    func testANewEmulatorThatCannotBeReadKeepsItsIni() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7")
        let ini = android.home.appendingPathComponent("Pixel_7.ini")
        let shown = android.scanner.scan().items
        let old = try XCTUnwrap(shown.first { $0.kind == .emulator })
        let delete = try XCTUnwrap(Actions.available(for: old).last)

        for file in [folder, ini] { try FileManager.default.removeItem(at: file) }
        try android.write("path=/Volumes/Not connected \(UUID().uuidString)/Pixel_7.avd\n", ini)
        XCTAssertEqual(android.scanner.scan().unreadIDs, ["avd:Pixel_7"])
        XCTAssertThrowsError(try Actions.performConfirmed(delete, on: old, shown: shown, android: android.scanner, dryRun: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ini.path))
    }

    /// Using an emulator, or losing its .ini, does not make it another one.
    func testAnEmulatorThatWasOnlyUsedCanStillBeDeleted() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7")
        let shown = android.scanner.scan().items
        let emulator = try XCTUnwrap(shown.first { $0.kind == .emulator })
        let delete = try XCTUnwrap(Actions.available(for: emulator).last)

        try android.write("more data", folder.appendingPathComponent("userdata-qemu.img.qcow2"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("config.ini"))
        try android.write("hw.ramSize=4096\n", folder.appendingPathComponent("config.ini"))
        try FileManager.default.removeItem(at: android.home.appendingPathComponent("Pixel_7.ini"))
        try Actions.performConfirmed(delete, on: emulator, shown: shown, android: android.scanner, dryRun: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Folders moved elsewhere, with a link in their place

    private func isThere(_ url: URL) -> Bool { DiskUsage.allocated(atPath: url.path) != nil }

    /// Moves a folder to "another disk" and leaves a link behind.
    private func moveAway(_ folder: URL, in android: AndroidFolders, as name: String = "moved") throws -> URL {
        let disk = android.root.appendingPathComponent("disk")
        let target = disk.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: target)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
        return target
    }

    /// avdmanager cannot make an emulator where a dead link is left, and does
    /// not say why.
    func testDeletingALinkedEmulatorTakesTheLinkToo() throws {
        for way in ["the .ini names the link", "with a slash", "the .ini names the folder", "no .ini"] {
            let android = try AndroidFolders(temporaryFolder())
            let link = try android.add("Pixel_7"), ini = android.home.appendingPathComponent("Pixel_7.ini")
            let folder = try moveAway(link, in: android, as: "Pixel_7.avd")
            switch way {
            case "with a slash": try android.write("path=\(link.path)/\n", ini)
            case "the .ini names the folder": try android.write("path=\(folder.path)\n", ini)
            case "no .ini": try FileManager.default.removeItem(at: ini)
            default: break
            }
            func run(_ suffix: String) throws -> CleanupAction {
                let shown = android.scanner.scan().items
                let emulator = try XCTUnwrap(shown.first { $0.kind == .emulator }, way)
                let action = try XCTUnwrap(Actions.available(for: emulator).first { $0.id.hasSuffix(suffix) })
                try Actions.performConfirmed(action, on: emulator, shown: shown, android: android.scanner, dryRun: false)
                return action
            }

            _ = try run(":wipe")
            XCTAssertTrue(isThere(link) && isThere(folder), "\(way): it is still in use")
            let command = try run(":delete").effect.shellDescription
            XCTAssertTrue(command.hasSuffix(" " + ActionEffect.quoted(link.path)), command)
            for gone in [folder, link, ini] { XCTAssertFalse(isThere(gone), "\(way): \(gone.lastPathComponent)") }
        }
    }

    /// The scan is minutes old by now. Only a link is taken for one.
    func testAFolderThatReplacedTheLinkIsLeftAlone() throws {
        for isLink in [false, true] {
            let android = try AndroidFolders(temporaryFolder())
            let link = try android.add("Pixel_7")
            let folder = try moveAway(link, in: android)
            try android.write("path=\(folder.path)\n", android.home.appendingPathComponent("Pixel_7.ini"))
            try android.write("x", folder.appendingPathComponent("AVD.conf"))
            let shown = android.scanner.scan().items
            let emulator = try XCTUnwrap(shown.first { $0.kind == .emulator })
            let delete = try XCTUnwrap(Actions.available(for: emulator).last)

            try FileManager.default.removeItem(at: link)
            try FileManager.default.createDirectory(at: link, withIntermediateDirectories: true)
            if isLink { _ = try moveAway(link, in: android, as: "other") }
            try android.write("precious", link.appendingPathComponent("file"))
            try Actions.performConfirmed(delete, on: emulator, shown: shown, android: android.scanner, dryRun: false)
            XCTAssertFalse(isThere(folder))
            XCTAssertTrue(isThere(link.appendingPathComponent("file")))
        }
    }

    func testALinkedSystemImageIsMeasuredAndDeleted() throws {
        let android = try AndroidFolders(temporaryFolder())
        let link = android.root.appendingPathComponent("sdk/" + AndroidFolders.image)
        try Data(repeating: 1, count: 3_000_000).write(to: link.appendingPathComponent("system.img"))
        try android.write("Pkg.Revision=1\n", link.appendingPathComponent("source.properties"))
        let folder = try moveAway(link, in: android)
        func image() throws -> (DiskItem, [DiskItem]) {
            let items = android.scanner.scan().items
            return (try XCTUnwrap(items.first { $0.kind == .systemImage }), items)
        }
        func delete() throws -> String {
            let (image, shown) = try image()
            let action = try XCTUnwrap(Actions.offered(for: image).last)
            return try Actions.performConfirmed(action, on: image, shown: shown, android: android.scanner, dryRun: false)
        }
        XCTAssertGreaterThanOrEqual(try image().0.bytes, 3_000_000)

        // An emulator can name the folder itself instead of the link.
        let config = try android.add("Pixel_7").appendingPathComponent("config.ini")
        try android.write("image.sysdir.1=\(folder.path)/\n", config)
        let (used, items) = try image()
        XCTAssertFalse(used.isOrphan)
        XCTAssertEqual(Inventory.dependents(of: used, in: items).map(\.id), ["avd:Pixel_7"])

        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/sleep")
        reader.arguments = ["30"]
        reader.standardInput = try FileHandle(forReadingFrom: folder.appendingPathComponent("system.img"))
        try reader.run()
        XCTAssertThrowsError(try delete(), "something has it open") {
            XCTAssertEqual($0.localizedDescription, "An emulator using Android 16 is running. Quit it first.")
        }
        reader.terminate()
        reader.waitUntilExit()

        XCTAssertEqual(try delete(), "Delete the system image: Android 16. Freed about 3 MB.")
        XCTAssertFalse(isThere(folder))
        XCTAssertFalse(isThere(link))
    }

    /// A link can lead anywhere, and what is there may be more than an image.
    func testALinkIsNoReasonToDeleteSomethingElse() throws {
        for other in ["documents", "another image"] {
            let android = try AndroidFolders(temporaryFolder())
            let link = android.root.appendingPathComponent("sdk/" + AndroidFolders.image)
            var folder = android.root.appendingPathComponent("Documents")
            if other == "another image" {
                folder = android.root.appendingPathComponent("sdk/system-images/android-35/google_apis/arm64-v8a")
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(other == "documents" ? "letter.txt" : "system.img")
            try android.write("precious", file)
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

            let items = android.scanner.scan().items
            let old = Date().addingTimeInterval(90 * 86_400)
            XCTAssertEqual(Inventory.suggestions(in: items, now: old).map(\.id), [], other)
            XCTAssertEqual(items.count, other == "documents" ? 1 : 2)
            for image in items {
                XCTAssertNotNil(image.undeletableReason, "\(other): \(image.id)")
                XCTAssertTrue(Actions.offered(for: image).isEmpty)
                let delete = try XCTUnwrap(Actions.available(for: image).last)
                XCTAssertThrowsError(try Actions.performConfirmed(
                    delete, on: image, shown: items, android: android.scanner, dryRun: false
                ))
            }
            XCTAssertTrue(isThere(file) && isThere(link), other)
        }
        XCTAssertFalse(AndroidScanner.isImageFolder(NSHomeDirectory()))
    }

    /// Without an .ini, the name of the link is all that says "emulator".
    func testALinkCalledAvdIsNotAnEmulatorByItself() throws {
        for content in ["letter.txt", "config.ini"] {
            let android = try AndroidFolders(temporaryFolder())
            try android.add("Pixel_7")
            let documents = android.root.appendingPathComponent("Documents")
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            let file = documents.appendingPathComponent(content)
            try android.write("precious", file)
            let link = android.home.appendingPathComponent("X.avd")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: documents)

            let shown = android.scanner.scan().items
            for item in shown where item.kind == .emulator {
                for action in Actions.available(for: item) {
                    _ = try? Actions.performConfirmed(action, on: item, shown: shown, android: android.scanner, dryRun: false)
                }
            }
            XCTAssertTrue(isThere(file) && isThere(link), content)
            XCTAssertEqual(shown.filter { $0.kind == .emulator }.map(\.id), ["avd:Pixel_7"], content)
        }
    }

    /// Two folders below a link to anything at all look just like an image.
    func testAnImageBehindAnyLinkHasToLookLikeOne() throws {
        let parts = AndroidFolders.image.split(separator: "/").map(String.init)
        for level in 1...4 {
            for files in [["letter.txt"], ["package.xml"], ["system.img"], ["system.img", "source.properties"]] {
                let android = try AndroidFolders(temporaryFolder())
                let link = android.root.appendingPathComponent("sdk/" + parts[0..<level].joined(separator: "/"))
                let image = android.root.appendingPathComponent("sdk/" + AndroidFolders.image)
                for file in files { try android.write("precious", image.appendingPathComponent(file)) }
                let folder = parts[level...].reduce(try moveAway(link, in: android)) { $0.appendingPathComponent($1) }

                let label = "link at \(link.lastPathComponent), \(files)"
                let isImage = files.count == 2
                let items = android.scanner.scan().items
                let item = try XCTUnwrap(items.first)
                XCTAssertEqual(item.isDeletable, isImage, label)
                XCTAssertEqual(Actions.offered(for: item).isEmpty, !isImage, label)
                let later = Date().addingTimeInterval(90 * 86_400)
                XCTAssertEqual(Inventory.suggestions(in: items, now: later).isEmpty, !isImage, label)

                let delete = try XCTUnwrap(Actions.available(for: item).last)
                _ = try? Actions.performConfirmed(delete, on: item, shown: items, android: android.scanner, dryRun: false)
                XCTAssertEqual(isThere(folder.appendingPathComponent(files[0])), !isImage, label)
            }
        }
    }

    func testAMovedEmulatorIsFoundThroughItsRelativePath() throws {
        let android = try AndroidFolders(temporaryFolder())
        try android.add("Pixel_7")
        try android.write(
            "path=/somewhere/before/Pixel_7.avd\npath.rel=avd/Pixel_7.avd\n", android.home.appendingPathComponent("Pixel_7.ini")
        )
        XCTAssertEqual(android.emulators().map(\.path), [android.home.appendingPathComponent("Pixel_7.avd").path])
    }

    /// Without its .ini it cannot be started, but its files are still there.
    func testALeftoverFolderIsStillListed() throws {
        let android = try AndroidFolders(temporaryFolder())
        try android.add("Old")
        try FileManager.default.removeItem(at: android.home.appendingPathComponent("Old.ini"))
        try android.add("Old", at: android.root.appendingPathComponent("elsewhere/Old.avd"))

        let found = android.emulators().sorted { $0.id < $1.id }
        XCTAssertEqual(found.map(\.id), ["avd:Old", "avd:Old.avd"], "ids stay unique")
        XCTAssertEqual(found.map(\.detail), ["Android 16", "Android 16, no longer in Android Studio"])
    }

    /// Deleting an emulator deletes whatever `path=` says.
    func testAnIniCannotPointDeletionAtSomethingElse() throws {
        let android = try AndroidFolders(temporaryFolder())
        let documents = android.root.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try android.write("path=\(documents.path)\n", android.home.appendingPathComponent("Wrong.ini"))
        for path in [NSHomeDirectory(), "/Users", "/"] {
            XCTAssertNotEqual(AndroidScanner.isEmulatorFolder(path), true, path)
            try android.write("path=\(path)\n", android.home.appendingPathComponent("Wrong.ini"))
            XCTAssertTrue(android.emulators().isEmpty, path)
        }
        XCTAssertEqual(AndroidScanner.isEmulatorFolder(documents.path), false)

        try android.write("x", documents.appendingPathComponent("config.ini"))
        try android.write("path=\(documents.path)\n", android.home.appendingPathComponent("Wrong.ini"))
        let unsure = android.scanner.scan()
        XCTAssertEqual(unsure.unreadIDs, ["avd:Wrong"])
        XCTAssertEqual(unsure.items.map(\.isUsageKnown), [false])
    }

    /// An .ini copied by hand still points to the first one's folder, so
    /// deleting either used to take the data of both.
    func testEmulatorsThatShareAFolderAreLeftAlone() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7")
        let copy = android.home.appendingPathComponent("Copy.ini")
        // The same folder, spelled another way where the disk allows that.
        let shouted = folder.path.uppercased()
        let path = FileManager.default.fileExists(atPath: shouted) ? shouted : folder.path
        try android.write("path=\(path)\n", copy)

        let items = android.scanner.scan().items
        let emulators = items.filter { $0.kind == .emulator }
        XCTAssertEqual(emulators.count, 2)
        for emulator in emulators {
            let other = emulator.id == "avd:Copy" ? "Pixel_7.ini" : "Copy.ini"
            XCTAssertEqual(Inventory.sharedFolderNote(of: emulator, in: items)?.hasPrefix(other + " points to the same folder"), true)
            for action in Actions.available(for: emulator) {
                XCTAssertThrowsError(try Actions.performConfirmed(
                    action, on: emulator, shown: items, android: android.scanner, dryRun: false
                ), action.id)
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("userdata-qemu.img").path))

        try FileManager.default.removeItem(at: copy)
        let left = android.scanner.scan().items
        let emulator = try XCTUnwrap(left.first { $0.kind == .emulator })
        XCTAssertNil(Inventory.sharedFolderNote(of: emulator, in: left))
        let delete = try XCTUnwrap(Actions.available(for: emulator).last)

        // Copied after the scan, so only the last check can know.
        try android.write("path=\(folder.path)\n", copy)
        XCTAssertThrowsError(try Actions.performConfirmed(delete, on: emulator, shown: left, android: android.scanner, dryRun: false))
        try FileManager.default.removeItem(at: copy)
        try Actions.performConfirmed(delete, on: emulator, shown: left, android: android.scanner, dryRun: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// Any folder on the way to an image can be a link to another disk.
    func testSystemImagesOnADisconnectedDiskAreNotGone() throws {
        let up = String(repeating: "../", count: 30)
        for link in ["sdk", "sdk/system-images", "sdk/system-images/android-36", "sdk/" + AndroidFolders.image] {
            for target in ["/Volumes/No Such Disk/x", up + "Volumes/No Such Disk/x"] {
                let android = try AndroidFolders(temporaryFolder())
                let url = android.root.appendingPathComponent(link)
                try FileManager.default.removeItem(at: url)
                try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
                XCTAssertEqual(android.scanner.scan().unread, [.systemImage], "\(link) to \(target)")

                try android.add("Pixel_7")
                XCTAssertEqual(android.emulators().map(\.detail), ["Android 16"], "\(link): nobody knows it is not installed")
            }
        }

        // The folder that holds the SDK, and a link that simply leads nowhere.
        let root = try temporaryFolder()
        let parent = root.appendingPathComponent("Android")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("avd"), withIntermediateDirectories: true)
        func unread() -> Set<ItemKind> {
            AndroidScanner(avdHome: root.appendingPathComponent("avd").path, sdkHome: parent.path + "/sdk").scan().unread
        }
        try FileManager.default.createSymbolicLink(atPath: parent.path, withDestinationPath: "/Volumes/No Such Disk/Android")
        XCTAssertEqual(unread(), [.systemImage])
        try FileManager.default.removeItem(at: parent)
        try FileManager.default.createSymbolicLink(atPath: parent.path, withDestinationPath: root.path + "/deleted")
        XCTAssertEqual(unread(), [])
    }

    /// Without an SDK, the emulator folder is the only sign of Android here.
    func testAnEmulatorFolderOnADisconnectedDiskIsNotGone() throws {
        let root = try temporaryFolder()
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        let files = FileManager.default
        try files.createSymbolicLink(atPath: path("avd"), withDestinationPath: "/Volumes/No Such Disk/avd")
        try files.createSymbolicLink(atPath: path(".android"), withDestinationPath: "/Volumes/No Such Disk/android")
        try files.createSymbolicLink(atPath: path("stale"), withDestinationPath: path("deleted"))

        let day: TimeInterval = 86_400, start = Date(timeIntervalSince1970: 1_800_000_000)
        let emulator = DiskItem(
            id: "avd:P", name: "P", detail: "", platform: .android, kind: .emulator, path: "/x", bytes: 5_000_000_000
        )
        for (home, isAway) in [("avd", true), (".android/avd", true), ("stale", false), ("none", false)] {
            let result = AndroidScanner(avdHome: path(home), sdkHome: path("sdk")).scan()
            XCTAssertEqual(result.unread, isAway ? [.emulator] : [], home)

            let store = HistoryStore(directory: root.appendingPathComponent("history-\(UUID().uuidString)"))
            store.record([emulator], at: start)
            let rows = store.record(
                result.items, unread: result.unread, unreadIDs: result.unreadIDs, at: start.addingTimeInterval(day)
            )
            let change = HistoryStore.netChange(in: rows, days: 30, now: start.addingTimeInterval(day))
            XCTAssertEqual(change?.bytes, isAway ? 0 : -5_000_000_000, home)
        }
    }

    func testAnEmulatorOnADisconnectedDiskKeepsImagesFromLookingUnused() throws {
        let android = try AndroidFolders(temporaryFolder())
        try android.write("path=/Volumes/No Such Disk/A.avd\n", android.home.appendingPathComponent("Away.ini"))
        let away = android.scanner.scan()
        XCTAssertEqual(away.unreadIDs, ["avd:Away"])
        XCTAssertEqual(away.items.map(\.isOrphan), [false])
        XCTAssertTrue(Inventory.suggestions(in: away.items).isEmpty)

        try android.write("path=/Users/nobody/A.avd\n", android.home.appendingPathComponent("Away.ini"))
        XCTAssertEqual(android.scanner.scan().items.map(\.isOrphan), [true], "its folder was simply deleted")
    }

    /// The .ini is the only thing that says where the folder is.
    func testAnUnreadableIniKeepsImagesFromLookingUnused() throws {
        let android = try AndroidFolders(temporaryFolder())
        try android.add("Pixel_7", at: android.root.appendingPathComponent("disk/My Emulator"))
        let ini = android.home.appendingPathComponent("Pixel_7.ini")

        for spoil in ["locked", "a link to nowhere"] {
            if spoil == "locked" {
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: ini.path)
            } else {
                try FileManager.default.removeItem(at: ini)
                try FileManager.default.createSymbolicLink(atPath: ini.path, withDestinationPath: "/Volumes/No Such Disk/P.ini")
            }
            let result = android.scanner.scan()
            XCTAssertEqual(result.unreadIDs, ["avd:Pixel_7"], spoil)
            XCTAssertEqual(result.items.map(\.isOrphan), [false], spoil)
            XCTAssertTrue(Inventory.suggestions(in: result.items).isEmpty, spoil)
            XCTAssertTrue(result.items.allSatisfy { Actions.offered(for: $0).isEmpty }, spoil)
        }
    }

    /// The emulator takes a full path as well as one that starts in the SDK.
    func testAnImageNamedByItsFullPathIsInUse() throws {
        let android = try AndroidFolders(temporaryFolder())
        let config = try android.add("Pixel_7").appendingPathComponent("config.ini")
        let sdk = android.root.appendingPathComponent("sdk")
        let link = android.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sdk)

        for path in ["\(sdk.path)/\(AndroidFolders.image)/", "\(link.path)/\(AndroidFolders.image)"] {
            try android.write("image.sysdir.1=\(path)\n", config)
            let items = android.scanner.scan().items
            let image = try XCTUnwrap(items.first { $0.kind == .systemImage })
            XCTAssertFalse(image.isOrphan, path)
            XCTAssertEqual(Inventory.dependents(of: image, in: items).map(\.id), ["avd:Pixel_7"], path)
            XCTAssertEqual(items.first { $0.kind == .emulator }?.detail, "Android 16", path)
        }

        // In another SDK: not this image, but not missing either.
        let other = android.root.appendingPathComponent("other/\(AndroidFolders.image)")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try android.write("image.sysdir.1=\(other.path)/\n", config)
        XCTAssertEqual(android.emulators().map(\.detail), ["Android 16"])
        XCTAssertEqual(android.scanner.scan().items.first { $0.kind == .systemImage }?.isOrphan, true)
        try FileManager.default.removeItem(at: other)
        XCTAssertEqual(android.emulators().map(\.detail), ["Its system image is not installed"])
    }

    func testAnUnreadableConfigKeepsImagesFromLookingUnused() throws {
        let android = try AndroidFolders(temporaryFolder())
        let config = try android.add("Pixel_7").appendingPathComponent("config.ini")

        for spoil in ["empty", "locked"] {
            try android.write("", config)
            if spoil == "locked" {
                try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: config.path)
            }
            let items = android.scanner.scan().items
            let image = try XCTUnwrap(items.first { $0.kind == .systemImage })
            XCTAssertFalse(image.isOrphan, spoil)
            XCTAssertTrue(Actions.offered(for: image).isEmpty, spoil)
            XCTAssertEqual(Inventory.unknownUsage(of: image, in: items), "Could not read what Pixel 7 runs on. It might be this.")
            XCTAssertEqual(items.first { $0.kind == .emulator }?.detail, "Could not read what it runs on")
        }

        try FileManager.default.removeItem(at: config)
        XCTAssertEqual(android.scanner.scan().items.first { $0.kind == .systemImage }?.isOrphan, true, "it cannot start")

        // One letter in another encoding used to hide the whole file.
        var latin = Data("avd.ini.displayname=T".utf8)
        latin.append(0xE9)
        latin.append(Data("l\nimage.sysdir.1=\(AndroidFolders.image)/\n".utf8))
        try latin.write(to: config)
        XCTAssertEqual(android.emulators().map(\.name), ["Tél"])
        XCTAssertEqual(android.scanner.scan().items.first { $0.kind == .systemImage }?.isOrphan, false)
    }

    func testAMissingSDKIsReportedWhenAnEmulatorNeedsOne() throws {
        let android = try AndroidFolders(temporaryFolder())
        let elsewhere = AndroidScanner(avdHome: android.home.path, sdkHome: "/tmp/does-not-exist")
        XCTAssertTrue(elsewhere.scan().unread.isEmpty, "nothing needs one")
        try android.add("Pixel_7")
        XCTAssertEqual(elsewhere.scan().unread, [.systemImage])
        XCTAssertTrue(android.scanner.scan().unread.isEmpty)
    }

    // MARK: - Which emulator is running

    /// Lock files outlive the emulator, and hold the number of a process that
    /// is long gone.
    func testALeftoverLockIsNotRunning() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7", files: ["userdata-qemu.img", "multiinstance.lock", "hardware-qemu.ini.lock"])
        try android.add("Pixel_7_Pro", files: ["userdata-qemu.img", "multiinstance.lock"])
        func running() -> [String] { android.emulators().filter(\.isRunning).map(\.id) }

        XCTAssertEqual(running(), [])
        let process = try hold(folder.deletingLastPathComponent().appendingPathComponent("Pixel_7_Pro.avd/userdata-qemu.img"))
        XCTAssertEqual(running(), ["avd:Pixel_7_Pro"], "the similar name is not mistaken for it")
        process.terminate()
    }

    /// The folder can have another name than the emulator, as after a rename.
    /// It used to read as stopped then, and its data could be wiped.
    func testARunningEmulatorIsProtectedWhateverItsFolderIsCalled() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add(
            "New_Name", at: android.home.appendingPathComponent("Old_Name.avd"),
            files: ["userdata-qemu.img", "multiinstance.lock"]
        )
        let data = folder.appendingPathComponent("userdata-qemu.img")
        let process = try hold(data)
        let items = android.scanner.scan().items
        var emulator = try XCTUnwrap(items.first { $0.kind == .emulator })
        XCTAssertEqual(emulator.id, "avd:New_Name")
        XCTAssertTrue(emulator.isRunning)

        // Even if the scan was wrong, the files have the last word.
        emulator.isRunning = false
        let wipe = try XCTUnwrap(Actions.available(for: emulator).first { $0.id.hasSuffix(":wipe") })
        XCTAssertThrowsError(try Actions.perform(wipe, on: emulator, in: [emulator], dryRun: false)) {
            XCTAssertEqual($0.localizedDescription, "New Name is running. Quit it first.")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.path))
        process.terminate()
    }

    /// adb answers before the emulator is gone, and a scan that comes too soon
    /// still finds it running.
    func testStoppingWaitsUntilTheFilesAreClosed() throws {
        let file = try temporaryFolder().appendingPathComponent("userdata-qemu.img")
        try Data([1]).write(to: file)
        let folder = file.deletingLastPathComponent().path
        let process = try hold(file, for: 2)
        XCTAssertFalse(DeviceControl.waitUntilUnused(folder: folder, timeout: 0))
        XCTAssertTrue(DeviceControl.waitUntilUnused(folder: folder, timeout: 20))
        XCTAssertFalse(process.isRunning)
    }

    // MARK: - What an action costs

    /// Erased data does not come back, so nothing may call that undoing.
    func testOnlyDownloadsCanBeUndone() {
        let device = simulator("1", bytes: 9_000_000_000)
        let avd = DiskItem(id: "avd:x", name: "x", detail: "", platform: .android, kind: .emulator, path: "", bytes: 9)
        for action in Actions.available(for: device) + Actions.available(for: avd) {
            XCTAssertNotNil(action.restore.loss, action.id)
            XCTAssertTrue(action.restore.sentence.hasPrefix("Afterwards: "), action.id)
        }
        XCTAssertEqual(
            Actions.available(for: runtime("A", provides: "ios")).map(\.restore.sentence),
            ["To undo: multi-gigabyte download from Apple, about 8 min"]
        )
        XCTAssertNil(Actions.available(for: simulator("2")).last?.restore.loss, "an empty one has nothing to lose")
    }

    /// Snapshots belong to the data that is wiped. userdata.img is what the
    /// emulator starts from, not something that was put on it.
    func testWipingTakesTheSnapshotsAndLeavesTheFactoryState() throws {
        let android = try AndroidFolders(temporaryFolder())
        let folder = try android.add("Pixel_7", files: [
            "userdata.img", "userdata-qemu.img", "userdata-qemu.img.qcow2", "cache.img", "cache.img.qcow2", "sdcard.img",
        ])
        func wipe() throws -> CleanupAction {
            let emulator = try XCTUnwrap(android.emulators().first)
            return try XCTUnwrap(Actions.available(for: emulator).first { $0.id.hasSuffix(":wipe") })
        }
        XCTAssertEqual(try wipe().restore.loss, "The apps and data on it are gone for good")

        let snapshot = folder.appendingPathComponent("snapshots/default_boot")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 3_000_000).write(to: snapshot.appendingPathComponent("ram.bin"))
        let action = try wipe()
        XCTAssertGreaterThanOrEqual(action.frees, 3_000_000)
        XCTAssertEqual(action.restore.loss, "The apps, data and snapshots on it are gone for good")

        let items = android.scanner.scan().items
        let emulator = try XCTUnwrap(items.first { $0.kind == .emulator })
        try Actions.performConfirmed(action, on: emulator, shown: items, android: android.scanner, dryRun: false)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
            ["config.ini", "sdcard.img", "userdata.img"]
        )
    }

    /// Pixel Fold was wiped with 4 GB free and would not start again.
    func testWipingWarnsWhenTheEmulatorCouldNotStartAgain() throws {
        let android = try AndroidFolders(temporaryFolder())
        try android.add("Pixel_7")
        let emulator = try XCTUnwrap(android.emulators().first)
        let wipe = try XCTUnwrap(Actions.available(for: emulator).first { $0.id.hasSuffix(":wipe") })
        let need: Int64 = 7_730_941_128   // the 7372.80 MB it asks for
        XCTAssertEqual(Double(try XCTUnwrap(wipe.spaceToStart)), Double(need), accuracy: 10)
        XCTAssertEqual(
            Actions.startWarning(for: wipe, free: 4_000_000_000),
            "It needs 7.7 GB free to start again, and this leaves about 4.0 GB"
        )
        XCTAssertNil(Actions.startWarning(for: wipe, free: 9_000_000_000))
        XCTAssertEqual(
            ["6442450944", "6G", "800M", "2048MB", "", "lots", "99999999999G"].map(AndroidScanner.size),
            [6_442_450_944, 6_442_450_944, 838_860_800, 2_147_483_648, nil, nil, nil]
        )
    }

    /// The commands are there to be read, and sooner or later pasted.
    func testRehearsedCommandsSurviveATerminal() throws {
        let paths = ["/Volumes/My Disk/a.avd", "/tmp/it's", "/plain/path_1.avd", "$HOME"]
        let text = ActionEffect.removePaths(paths).shellDescription
        XCTAssertEqual(text, #"rm -rf '/Volumes/My Disk/a.avd' '/tmp/it'\''s' /plain/path_1.avd '$HOME'"#)
        let echoed = try Shell.run("/bin/sh", ["-c", text.replacingOccurrences(of: "rm -rf", with: #"printf '%s\n'"#)])
        XCTAssertEqual(echoed.stdout.split(separator: "\n").map(String.init), paths)
    }

    func testOfferedActionsAreInOrderAndWorthDoing() {
        let used = Actions.offered(for: simulator("1", bytes: 2_000_000_000))
        XCTAssertEqual(used.map(\.verb), ["Erase", "Delete"])
        XCTAssertEqual(used.map(\.restore.approximateMinutes), used.map(\.restore.approximateMinutes).sorted())
        XCTAssertEqual(Actions.offered(for: simulator("1", bytes: 18_000_000)).map(\.verb), ["Delete"], "nothing to erase")
    }

    func testUsageAndNames() {
        let base = runtime("A", provides: "ios")
        let duos = [simulator("1", name: "iPhone Duo", runtime: "ios"), simulator("2", name: "iPhone Duo", runtime: "ios")]
        XCTAssertEqual(Inventory.usage(of: base, in: [base]), "Not used by anything")
        XCTAssertEqual(Inventory.usage(of: base, in: [base] + duos), "Used by 2 empty simulators")
        XCTAssertEqual(Inventory.names(of: duos), "iPhone Duo (2)")
        XCTAssertEqual(Inventory.names(of: ["a", "b", "c", "d"].map { simulator($0, name: $0) }), "a, b, c and 1 more")
    }

    func testDeviceTypesHaveTheirOwnIcon() {
        let types = ["iPhone-Duo", "iPhone-18-Pro", "iPad-mini-A20-Pro", "Apple-Watch-Series-12-46mm", "Apple-TV-4K"]
        XCTAssertEqual(
            types.map { SimctlScanner.form(ofDeviceType: "com.apple.CoreSimulator.SimDeviceType." + $0) },
            [.foldable, .phone, .tablet, .watch, .tv]
        )
    }

    func testSimulatorsMidTransitionCountAsRunning() {
        XCTAssertTrue(SimctlScanner.isRunning(state: "Booted"))
        XCTAssertTrue(SimctlScanner.isRunning(state: "Shutting Down"))
        XCTAssertFalse(SimctlScanner.isRunning(state: "Shutdown"))
        XCTAssertFalse(SimctlScanner.isRunning(state: nil))
    }

    func testAndroidScanLinksEmulatorsToTheirImage() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("android-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let key = "system-images/android-36/google_apis/arm64-v8a"
        try files.createDirectory(at: root.appendingPathComponent("sdk/" + key), withIntermediateDirectories: true)
        for (name, image) in [("Pixel_9", key), ("Old_One", "system-images/android-30/google_apis/arm64-v8a")] {
            let avd = root.appendingPathComponent("avd/\(name).avd")
            try files.createDirectory(at: avd, withIntermediateDirectories: true)
            try "image.sysdir.1=\(image)/\n"
                .write(to: avd.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
            try "path=\(avd.path)\n"
                .write(to: root.appendingPathComponent("avd/\(name).ini"), atomically: true, encoding: .utf8)
        }

        let items = AndroidScanner(
            avdHome: root.appendingPathComponent("avd").path, sdkHome: root.appendingPathComponent("sdk").path
        ).scan().items
        let image = try XCTUnwrap(items.first { $0.kind == .systemImage })
        XCTAssertEqual(image.name, "Android 16")
        XCTAssertFalse(image.isOrphan)
        XCTAssertEqual(Inventory.dependents(of: image, in: items).map(\.name), ["Pixel 9"])
        XCTAssertEqual(items.first { $0.name == "Pixel 9" }?.detail, "Android 16")
        XCTAssertEqual(items.first { $0.name == "Old One" }?.detail, "Its system image is not installed")
    }
}
