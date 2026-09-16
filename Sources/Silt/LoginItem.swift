import Foundation
import ServiceManagement

/// Registering as a login item only works from a real .app bundle. Run through
/// `swift run` there is no bundle identifier, so the toggle is hidden rather
/// than offered and then silently failing.
enum LoginItem {

    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    static func set(_ enabled: Bool) {
        guard isAvailable else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Silt: could not change the login item: \(error.localizedDescription)")
        }
    }
}
