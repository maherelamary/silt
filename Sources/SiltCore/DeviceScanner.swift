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
    public func scanAll() -> ScanResult {
        var result = android.scan()
        if FileManager.default.fileExists(atPath: "/usr/bin/xcrun") {
            let apple = simctl.scan()
            result.items += apple.items
            result.unread.formUnion(apple.unread)
        }
        result.items.sort { $0.bytes > $1.bytes }
        return result
    }

    /// One platform's devices as they are right now, without measuring them.
    /// That takes a fraction of a second, where a scan takes a few. nil when
    /// they could not be listed. Blocking, like `scanAll`.
    public func devices(on platform: Platform) -> ScanResult? {
        guard platform == .ios else { return android.currentDevices() }
        // Not worth waiting for as long as a scan does.
        var simctl = simctl
        simctl.patience = min(simctl.patience, 10)
        return simctl.currentDevices()
    }
}
