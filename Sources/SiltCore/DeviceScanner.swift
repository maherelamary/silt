import Foundation

/// Runs both platform scanners and records the result in history.
///
/// Named `DeviceScanner` rather than `Scanner` so it never collides with
/// `Foundation.Scanner` at a call site that imports both.
public struct DeviceScanner: Sendable {

    public var simctl: SimctlScanner
    public var android: AndroidScanner

    public init(simctl: SimctlScanner = SimctlScanner(), android: AndroidScanner = AndroidScanner()) {
        self.simctl = simctl
        self.android = android
    }

    /// Blocking. Call this off the main thread.
    public func scanAll() -> [DiskItem] {
        var items: [DiskItem] = []
        if FileManager.default.fileExists(atPath: "/usr/bin/xcrun") {
            items += simctl.scan()
        }
        items += android.scan()
        return items.sorted { $0.bytes > $1.bytes }
    }
}
