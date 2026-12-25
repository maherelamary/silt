import Foundation
import SiltCore

@MainActor
final class AppModel: ObservableObject {

    /// Below this a device folds into a single "N smaller" row. On a real
    /// machine most simulators are near-empty shells sitting at a few MB each;
    /// without this they bury the handful that actually cost something.
    static let smallItemThreshold: Int64 = 500_000_000

    /// Every growth figure and trend line in the panel covers this period.
    static let growthDays = 30

    /// Opening the panel rescans unless the last scan is fresher than this.
    static let staleAfter: TimeInterval = 60

    /// An action the user has asked for but not yet confirmed.
    ///
    /// Dry run deliberately does NOT skip this step. It gates the effect only —
    /// every guard, every check and this confirmation happen exactly as they
    /// would for a live run, so what you rehearse is what you get.
    struct PendingAction: Identifiable {
        let id: String
        let action: CleanupAction
        /// An id, not a copy — the item can change or disappear underneath a
        /// confirmation that is sitting open, most obviously when the device
        /// is stopped from inside that very sheet.
        let itemID: String
        var xcode = XcodeState.checking
    }

    /// Not knowing is a state of its own: it must not pass for "closed".
    enum XcodeState { case checking, open, closed, unknown }

    /// What came of the last action the user confirmed. Lives at the model
    /// level rather than inside a screen, because the screen that started it
    /// may not exist any more by the time there is something to report.
    enum Outcome: Equatable {
        case rehearsed(String)   // dry run: the command that would have run
        case completed(String)
        case failed(String)

        var message: String {
            switch self {
            case .rehearsed(let text), .completed(let text), .failed(let text): return text
            }
        }
    }

    struct DeviceRows {
        let shown: [DiskItem]
        let folded: [DiskItem]

        /// "8 empty simulators" says more than "8 smaller items".
        var foldedLabel: String {
            let noun = folded.first?.platform == .android ? "emulators" : "simulators"
            return "\(folded.count) \(folded.allSatisfy(\.isEmpty) ? "empty" : "smaller") \(noun)"
        }
    }

    @Published private(set) var items: [DiskItem] = []
    @Published private(set) var snapshots: [Snapshot] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastScan: Date?

    /// Kinds the last scan could not list. What is shown of them is older.
    @Published private(set) var unread: Set<ItemKind> = []

    /// Single devices the last scan knows of but could not read.
    @Published private(set) var unreadIDs: Set<String> = []

    /// The selection is an **id**, never a copy of the item.
    ///
    /// Holding a snapshot meant the detail screen could outlive the thing it
    /// described — delete an emulator and you were left looking at a page for
    /// something that no longer existed. An id simply stops resolving, so the
    /// invalid state cannot be represented at all.
    @Published private(set) var selectedID: String?

    var selectedItem: DiskItem? {
        item(for: selectedID)
    }

    func item(for id: String?) -> DiskItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    @Published var expandedPlatforms: Set<Platform> = []

    /// Whether the suggestions screen is open. A selected item sits on top of
    /// it, so going back from the item returns here.
    @Published private(set) var isReviewing = false

    @Published private(set) var detailEntries: [DiskEntry] = []
    @Published private(set) var detailActions: [CleanupAction] = []
    @Published private(set) var isLoadingDetail = false
    @Published private(set) var outcome: Outcome?
    @Published private(set) var pendingAction: PendingAction?
    @Published private(set) var isStopping = false

    /// What is being done right now, while a confirmed action runs.
    @Published private(set) var activity: String? {
        didSet {
            guard activity == nil else { return }
            let due = waitingForIdle
            waitingForIdle = []
            due.forEach { $0() }
        }
    }
    private var waitingForIdle: [() -> Void] = []

    /// Runs this right away, or once the action under way is done. Quitting
    /// goes through here: a wipe that stops half way leaves an emulator with
    /// files that do not belong together.
    func whenIdle(_ then: @escaping () -> Void) {
        if activity == nil { then() } else { waitingForIdle.append(then) }
    }

    /// On again after every start. Cannot be switched while something is being
    /// done, because whatever is under way keeps the setting it began with.
    @Published var dryRun = true

    var isBusy: Bool { activity != nil || isStopping }

    @Published var opensAtLogin: Bool = LoginItem.isEnabled {
        didSet { LoginItem.set(opensAtLogin) }
    }

    private let store: HistoryStore
    /// Everything the model finds out or does goes through this one, so that
    /// tests can put made-up devices in its place.
    private let scanner: DeviceScanner
    private var rescanWhenDone = false

    init(store: HistoryStore = HistoryStore(), scanner: DeviceScanner = DeviceScanner()) {
        self.store = store
        self.scanner = scanner
        snapshots = store.load()
    }

    // MARK: - Totals

    var total: Int64 { items.reduce(0) { $0 + $1.bytes } }

    func total(for platform: Platform) -> Int64 {
        items.filter { $0.platform == platform }.reduce(0) { $0 + $1.bytes }
    }

    var deviceTotal: Int64 { items.filter { !$0.isBase }.reduce(0) { $0 + $1.bytes } }
    var baseTotal: Int64 { items.filter(\.isBase).reduce(0) { $0 + $1.bytes } }

    var netChange: SizeChange? {
        HistoryStore.netChange(in: snapshots, days: Self.growthDays)
    }

    var suggestions: [Suggestion] { Inventory.suggestions(in: items, history: snapshots) }

    /// Says which numbers to distrust after a scan that could not read
    /// everything. Without it an unreadable platform looks like an empty one.
    var unreadNote: String? {
        let names: [(ItemKind, String)] = [
            (.simulator, "simulators"), (.runtime, "runtimes"),
            (.emulator, "emulators"), (.systemImage, "system images"),
        ]
        let missed = names.filter { unread.contains($0.0) }.map(\.1)
            + unreadIDs.sorted().map {
                $0.dropFirst(ItemKind.emulator.idPrefix.count).replacingOccurrences(of: "_", with: " ")
            }
        guard !missed.isEmpty else { return nil }
        let isKnown = items.contains { unread.contains($0.kind) || unreadIDs.contains($0.id) }
        let isOne = unread.isEmpty && unreadIDs.count == 1
        return "Could not read \(missed.formatted(.list(type: .and).locale(Locale(identifier: "en")))). "
            + (isKnown ? "Showing the last known size\(isOne ? "" : "s")."
                       : "\(isOne ? "It is" : "They are") missing from this total.")
    }

    // MARK: - Rows

    /// Folds small devices away, except a running one, which should never be
    /// hidden, and a lone one, which takes the same row either way.
    func devices(for platform: Platform) -> DeviceRows {
        let all = items.filter { $0.platform == platform && !$0.isBase }.sorted { $0.bytes > $1.bytes }
        var small = all.filter { $0.bytes < Self.smallItemThreshold && !$0.isRunning }
        // Never show an empty section just because everything is small.
        if small.count == all.count { small = Array(small.dropFirst(3)) }
        guard small.count > 1 else { return DeviceRows(shown: all, folded: []) }

        let folded = Set(small.map(\.id))
        let expanded = expandedPlatforms.contains(platform)
        return DeviceRows(shown: expanded ? all : all.filter { !folded.contains($0.id) }, folded: small)
    }

    func bases(for platform: Platform) -> [DiskItem] {
        items.filter { $0.platform == platform && $0.isBase }.sorted {
            let counts = (dependents(of: $0).count, dependents(of: $1).count)
            return counts.0 == counts.1 ? $0.name < $1.name : counts.0 > counts.1
        }
    }

    func dependents(of item: DiskItem) -> [DiskItem] { Inventory.dependents(of: item, in: items) }
    func base(of item: DiskItem) -> DiskItem? { Inventory.base(of: item, in: items) }
    func usage(of item: DiskItem) -> String { Inventory.usage(of: item, in: items) }

    func toggleExpansion(_ platform: Platform) {
        if expandedPlatforms.contains(platform) {
            expandedPlatforms.remove(platform)
        } else {
            expandedPlatforms.insert(platform)
        }
    }

    // MARK: - History

    /// Runtimes and system images are downloads of a fixed size. Any change
    /// in one is a reinstall, not growth.
    func growth(for item: DiskItem) -> SizeChange? {
        guard !item.isBase else { return nil }
        return HistoryStore.growth(for: item.id, in: snapshots, days: Self.growthDays, since: item.addedAt)
    }

    /// Anything gaining more than a gigabyte a week is worth flagging. A first
    /// boot or one busy hour says nothing about a week, so that takes a few
    /// days of history.
    func isGrowingFast(_ item: DiskItem) -> Bool {
        guard let growth = growth(for: item), growth.seconds >= 3 * 86_400 else { return false }
        return Double(growth.bytes) / Double(growth.days) * 7 > 1_000_000_000
    }

    /// A flat line is noise, not information — it reads as a stray slider.
    func trend(for item: DiskItem, points: Int = 12) -> [SizePoint]? {
        guard !item.isBase else { return nil }
        let values = HistoryStore.points(
            for: item.id, in: snapshots, days: Self.growthDays, maximumPoints: points,
            since: item.addedAt, adding: item.notInHistory
        )
        guard values.count > 1, values.contains(where: { $0.bytes != values[0].bytes }) else { return nil }
        return values
    }

    // MARK: - Scanning

    /// Called whenever the panel opens, so it never shows hours-old sizes. A
    /// scan that could not read everything is worth repeating right away.
    func scanIfStale() {
        if isScanning { return }
        if unread.isEmpty, let lastScan, Date().timeIntervalSince(lastScan) < Self.staleAfter { return }
        scan()
    }

    func scan() {
        // A scan already under way may have read the disk before whatever
        // prompted this one, so go round again instead of dropping it.
        guard !isScanning else { rescanWhenDone = true; return }
        isScanning = true

        let store = self.store, scanner = self.scanner
        Task {
            let result = await Task.detached(priority: .utility) { () -> (ScanResult, [Snapshot]) in
                let found = scanner.scanAll()
                return (found, store.record(found.items, unread: found.unread, unreadIDs: found.unreadIDs))
            }.value

            self.isScanning = false
            // Something was changed while this scan was reading the disk. It
            // would bring back a device that is gone, or call one running that
            // has just been shut down.
            if self.rescanWhenDone {
                self.rescanWhenDone = false
                self.scan()
                return
            }

            self.items = result.0.filled(from: self.items)
            self.unread = result.0.unread
            self.unreadIDs = result.0.unreadIDs
            self.snapshots = result.1
            self.lastScan = Date()
            self.reconcileSelection()
        }
    }

    // MARK: - Detail

    func select(_ item: DiskItem) {
        selectedID = item.id
        outcome = nil
        detailEntries = []
        detailActions = []
        loadDetail(for: item)
    }

    func openReview() {
        // One suggestion needs no list of its own.
        let suggestions = self.suggestions
        if suggestions.count == 1 {
            select(suggestions[0].item)
        } else {
            isReviewing = true
        }
    }

    func closeReview() {
        isReviewing = false
    }

    func clearSelection() {
        selectedID = nil
        detailEntries = []
        detailActions = []
    }

    /// Run after every scan. If the selected item is gone the panel falls back
    /// to the list on its own, because `selectedItem` stops resolving; this
    /// just clears the dangling id and refreshes what is still there.
    private func reconcileSelection(reloading: Bool = true) {
        if let pending = pendingAction {
            if let item = item(for: pending.itemID) {
                // Its numbers and its paths belong to the emulator before this
                // one. Going away without a word would look like a glitch.
                if pending.action.isOutdated(for: item) {
                    pendingAction = nil
                    outcome = .failed(ActionError.replaced(item.name).localizedDescription)
                }
            } else {
                pendingAction = nil
            }
        }
        if suggestions.isEmpty { isReviewing = false }
        guard let item = selectedItem else {
            if selectedID != nil { clearSelection() }
            return
        }
        if reloading { loadDetail(for: item) }
    }

    /// Both the breakdown and the action list walk the disk, so they are built
    /// once here rather than recomputed on every redraw of the detail screen.
    private func loadDetail(for item: DiskItem) {
        isLoadingDetail = true
        let breakdown = Task.detached(priority: .utility) { DiskUsage.breakdown(of: item) }
        let offered = Task.detached(priority: .utility) { Actions.offered(for: item) }
        Task {
            // Finding out what the actions free takes longer.
            let entries = await breakdown.value
            guard self.selectedID == item.id else { return }
            self.detailEntries = entries

            let actions = await offered.value
            guard self.selectedID == item.id else { return }
            self.detailActions = actions
            self.isLoadingDetail = false
        }
    }

    // MARK: - Confirming an action

    func confirm(_ action: CleanupAction, on item: DiskItem) {
        pendingAction = PendingAction(id: action.id, action: action, itemID: item.id)
        checkXcode()
    }

    /// Deleting a runtime out from under a live Xcode is the one case worth
    /// checking beyond the item itself. It shells out, so it happens here
    /// rather than while the confirmation is drawing, and again whenever an
    /// app opens or quits, so that quitting Xcode is enough to carry on.
    func checkXcode() {
        guard let pending = pendingAction, item(for: pending.itemID)?.kind == .runtime else { return }
        Task {
            let running = await Task.detached(priority: .userInitiated) {
                Shell.isProcessRunning("Xcode")
            }.value
            guard self.pendingAction?.id == pending.id else { return }
            self.pendingAction?.xcode = running.map { $0 ? .open : .closed } ?? .unknown
        }
    }

    func cancelPendingAction() {
        pendingAction = nil
    }

    func commitPendingAction() {
        guard let pending = pendingAction, let item = item(for: pending.itemID) else {
            pendingAction = nil
            return
        }
        pendingAction = nil
        run(pending.action, on: item)
    }

    // MARK: - Stopping a running device

    /// Asks a booted simulator or emulator to shut down, so the action behind
    /// it can proceed. Both paths shut down properly rather than killing a
    /// process — see DeviceControl.
    func stop(_ item: DiskItem) {
        guard !isStopping else { return }
        isStopping = true
        let dryRun = self.dryRun, scanner = self.scanner

        Task {
            let (result, devices) = await Task.detached(priority: .userInitiated) {
                let result = Result { try DeviceControl.stop(item, dryRun: dryRun, simctl: scanner.simctl) }
                return (result, dryRun ? nil : scanner.devices(on: item.platform))
            }.value

            self.isStopping = false
            // This is what flips isRunning, which is what re-enables the button
            // the user is looking at. After a failure too: the device may have
            // been closed some other way.
            if let devices { self.items = devices.updating(self.items, on: item.platform) }
            self.reconcileSelection(reloading: false)
            switch result {
            case .success(let message):
                self.outcome = dryRun ? .rehearsed(message) : .completed(message)
            case .failure(let error):
                self.outcome = .failed(error.localizedDescription)
            }
            if !dryRun { self.scan() }
        }
    }

    /// Dry run gates the effect only: the same confirmation leads here either
    /// way. A live run lists the devices again first, because the scan the
    /// user was looking at may be out of date.
    private func run(_ action: CleanupAction, on item: DiskItem) {
        guard activity == nil else { return }
        if dryRun {
            outcome = .rehearsed(Actions.rehearse(action, on: item, in: items))
            return
        }

        outcome = nil
        activity = "\(action.title): \(item.name)"
        // The confirmation was drawn from exactly these.
        let scanned = items, scanner = self.scanner

        Task {
            let (result, devices, size) = await Task.detached(priority: .userInitiated) {
                let result = Result {
                    try Actions.performConfirmed(
                        action, on: item, shown: scanned,
                        simctl: scanner.simctl, android: scanner.android, dryRun: false
                    )
                }
                // Next to nothing is left to measure after an erase or a wipe.
                let isSmaller = (try? result.get()) != nil && !action.removesItem
                let size = isSmaller ? DiskUsage.treeSize(atPath: item.path) + item.logBytes : nil
                return (result, scanner.devices(on: item.platform), size)
            }.value

            self.activity = nil
            if let devices { self.items = devices.updating(self.items, on: item.platform) }
            switch result {
            case .success(let message):
                self.outcome = .completed(message)
                self.apply(action, to: item, size: size)
                // Leave the detail screen immediately when its subject is
                // gone, rather than showing a stale page until the rescan
                // catches up.
                if action.removesItem, self.selectedID == item.id { self.clearSelection() }
            case .failure(let error):
                self.outcome = .failed(error.localizedDescription)
            }
            self.reconcileSelection(reloading: size != nil)
            self.scan()
        }
    }

    /// Shows what an action did as soon as it is done. The scan that follows
    /// measures everything again, which takes seconds. Until then the panel
    /// would go on showing the old size, or offer to delete what is gone.
    private func apply(_ action: CleanupAction, to item: DiskItem, size: Int64?) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        if let size {
            items[index].bytes = size
            items[index].notInHistory = 0
            items.sort { $0.bytes > $1.bytes }
        } else if item.kind == .runtime {
            // simctl goes on deleting it in the background.
            items[index].state = "Deleting"
        } else if action.removesItem {
            items.remove(at: index)
        }
    }

    func dismissOutcome() {
        outcome = nil
    }
}
