import SwiftUI
import AppKit

/// A bare SwiftPM executable has no Info.plist, so there is no LSUIElement
/// key and AppKit would give it a regular Dock icon. Setting the policy at
/// launch is what makes it behave as a menu bar app under `swift run`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// For a quit that comes from outside: logging out, or `make install`.
    ///
    /// While macOS waits for the answer it runs nothing that is queued behind
    /// whatever asked to quit. Asked from a task, the answer would be behind it
    /// and never come, so the app's own menu calls `whenIdle` first instead.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.activity == nil { return .terminateNow }
        model.whenIdle { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main
struct SiltApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: appDelegate.model)
        } label: {
            Image(nsImage: MenuBarIcon.image).accessibilityLabel("Silt")
        }
        .menuBarExtraStyle(.window)
    }
}
