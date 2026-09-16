import SwiftUI
import AppKit

/// A bare SwiftPM executable has no Info.plist, so there is no LSUIElement
/// key and AppKit would give it a regular Dock icon. Setting the policy at
/// launch is what makes it behave as a menu bar app under `swift run`.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

@main
struct SiltApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Silt", systemImage: "internaldrive") {
            PanelView(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
