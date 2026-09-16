import Foundation
import SiltCore

@MainActor
final class AppModel: ObservableObject {

    /// Below this an item folds into a single "N smaller items" row. On a real
    /// machine most simulators are near-empty shells sitting at a few MB each;
    /// without this they bury the handful that actually cost something.
    static let smallItemThreshold: Int64 = 500_000_000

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
        /// nil while still being checked.
        var xcodeIsRunning: Bool?
    }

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

    struct PlatformRows {
        let shown: [DiskItem]
        let hiddenCount: Int
        let hiddenBytes: Int64
    }

    @Published private(set) var items: [DiskItem] = []
    @Published private(set) var snapshots: [Snapshot] = []
    @Published private(set) var isScanning = false
    @Published private(set) var lastScan: Date?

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

    @Published private(set) var detailEntries: [DiskEntry] = []
    @Published private(set) var detailActions: [CleanupAction] = []
    @Published private(set) var isLoadingDetail = false
    @Published private(set) var outcome: Outcome?
    @Published private(set) var pendingAction: PendingAction?
    @Published private(set) var isStopping = false

    @Published var dryRun: Bool = Actions.dryRun {
        didSet { Actions.dryRun = dryRun }
    }

    @Published var opensAtLogin: Bool = LoginItem.isEnabled {
        didSet { LoginItem.set(opensAtLogin) }
    }

    private let store = HistoryStore()

    init() {
        snapshots = store.load()
    }

    // MARK: - Totals

    var total: Int64 { items.reduce(0) { $0 + $1.bytes } }

    var reclaimable: Int64 {
        items.filter { $0.isOrphan }.reduce(0) { $0 + $1.bytes }
    }

    func total(for platform: Platform) -> Int64 {
        items.filter { $0.platform == platform }.reduce(0) { $0 + $1.bytes }
    }

    var growthLast30Days: Int64 {
        items.reduce(0) { running, item in
            running + (growth(for: item)?.bytes ?? 0)
        }
    }

    // MARK: - Rows

    func rows(for platform: Platform) -> PlatformRows {
        let all = items.filter { $0.platform == platform }.sorted { $0.bytes > $1.bytes }
        guard !expandedPlatforms.contains(platform) else {
            return PlatformRows(shown: all, hiddenCount: 0, hiddenBytes: 0)
        }

        var shown = all.filter { $0.bytes >= Self.smallItemThreshold }
        // Never show an empty section just because everything is small.
        if shown.isEmpty { shown = Array(all.prefix(3)) }

        let shownIDs = Set(shown.map { $0.id })
        let hidden = all.filter { !shownIDs.contains($0.id) }
        return PlatformRows(
            shown: shown,
            hiddenCount: hidden.count,
            hiddenBytes: hidden.reduce(0) { $0 + $1.bytes }
        )
    }

    func toggleExpansion(_ platform: Platform) {
        if expandedPlatforms.contains(platform) {
            expandedPlatforms.remove(platform)
        } else {
            expandedPlatforms.insert(platform)
        }
    }

    // MARK: - History

    func growth(for item: DiskItem) -> (bytes: Int64, days: Int)? {
        HistoryStore.growth(for: item.id, in: snapshots, days: 30)
    }

    func series(for item: DiskItem) -> [Int64] {
        HistoryStore.series(for: item.id, in: snapshots)
    }

    /// A flat line is noise, not information — it reads as a stray slider.
    func trend(for item: DiskItem) -> [Int64]? {
        let values = series(for: item)
        guard values.count > 1, values.min() != values.max() else { return nil }
        return values
    }

    // MARK: - Scanning

    func scan() {
        guard !isScanning else { return }
        isScanning = true

        let store = self.store
        Task {
            let result = await Task.detached(priority: .utility) { () -> ([DiskItem], [Snapshot]) in
                let found = DeviceScanner().scanAll()
                return (found, store.record(found))
            }.value

            self.items = result.0
            self.snapshots = result.1
            self.lastScan = Date()
            self.isScanning = false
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

    func clearSelection() {
        selectedID = nil
        detailEntries = []
        detailActions = []
    }

    /// Run after every scan. If the selected item is gone the panel falls back
    /// to the list on its own, because `selectedItem` stops resolving; this
    /// just clears the dangling id and refreshes what is still there.
    private func reconcileSelection() {
        if let pending = pendingAction, item(for: pending.itemID) == nil {
            pendingAction = nil
        }
        guard let item = selectedItem else {
            if selectedID != nil { clearSelection() }
            return
        }
        loadDetail(for: item)
    }

    /// Both the breakdown and the action list walk the disk, so they are built
    /// once here rather than recomputed on every redraw of the detail screen.
    private func loadDetail(for item: DiskItem) {
        isLoadingDetail = true
        Task {
            let loaded = await Task.detached(priority: .utility) { () -> ([DiskEntry], [CleanupAction]) in
                let entries = item.path.isEmpty ? [] : DiskUsage.children(atPath: item.path)
                return (entries, Actions.available(for: item))
            }.value

            guard self.selectedID == item.id else { return }
            self.detailEntries = loaded.0
            self.detailActions = loaded.1
            self.isLoadingDetail = false
        }
    }

    // MARK: - Confirming an action

    func confirm(_ action: CleanupAction, on item: DiskItem) {
        pendingAction = PendingAction(id: action.id, action: action, itemID: item.id)

        // Deleting a runtime out from under a live Xcode is the one case worth
        // checking beyond the item itself. It shells out, so it happens here
        // rather than while the confirmation is drawing.
        guard item.kind == .runtime else { return }
        Task {
            let running = await Task.detached(priority: .userInitiated) {
                Shell.isProcessRunning("Xcode")
            }.value
            guard self.pendingAction?.id == action.id else { return }
            self.pendingAction?.xcodeIsRunning = running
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

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
                do { return .success(try DeviceControl.stop(item)) }
                catch { return .failure(error) }
            }.value

            self.isStopping = false
            switch result {
            case .success(let message):
                self.outcome = Actions.dryRun ? .rehearsed(message) : .completed(message)
                // The scan is what flips isRunning, which is what re-enables
                // the button the user is looking at.
                if !Actions.dryRun { self.scan() }
            case .failure(let error):
                self.outcome = .failed(error.localizedDescription)
            }
        }
    }

    /// Dry run gates the effect only. Everything up to here — the guards, the
    /// checks, the confirmation — has already happened identically either way.
    private func run(_ action: CleanupAction, on item: DiskItem) {
        do {
            let detail = try Actions.perform(action, on: item)

            if dryRun {
                outcome = .rehearsed(detail)
                return
            }

            outcome = .completed("\(action.title) — freed about \(Format.bytes(action.frees))")

            // Leave the detail screen immediately when its subject is gone,
            // rather than showing a stale page until the rescan catches up.
            if action.removesItem { clearSelection() }
            scan()
        } catch {
            outcome = .failed(error.localizedDescription)
        }
    }

    func dismissOutcome() {
        outcome = nil
    }
}
