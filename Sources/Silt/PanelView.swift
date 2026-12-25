import SwiftUI
import AppKit
import Combine
import SiltCore

/// Decides which screen is showing, and keeps the footer and the result of the
/// last action in place underneath all of them.
struct PanelView: View {

    static let width: CGFloat = 400

    /// The scrolling region is pinned between these. The minimum matters as
    /// much as the maximum: without it the panel collapses to whatever the
    /// content happens to be, so folding the small items away made the whole
    /// window shrink. A steady height is easier to live with than one that
    /// jumps every scan.
    nonisolated static let listMinHeight: CGFloat = 380

    /// Tall enough for both platforms on most Macs, without running off the
    /// bottom of a small screen. What is around the list is measured, because
    /// a warning or the result of an action can add a lot to it. On a really
    /// small screen even the minimum gives way.
    static func listHeight(around: CGFloat, screen: CGFloat) -> CGFloat {
        min(620, max(200, screen - around - 12))
    }

    @ObservedObject var model: AppModel

    /// Only a first guess, until the parts have been laid out once.
    @State private var heightAroundList: CGFloat = 270

    private var listHeight: CGFloat {
        Self.listHeight(around: heightAroundList, screen: NSScreen.main?.visibleFrame.height ?? 900)
    }

    /// Any app will do: asking whether Xcode is running costs next to nothing.
    /// The short delay is for one that is only just gone.
    private static let appsChanged = [
        NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
    ].map { NSWorkspace.shared.notificationCenter.publisher(for: $0) }
        .reduce(Empty().eraseToAnyPublisher()) { $0.merge(with: $1).eraseToAnyPublisher() }
        .delay(for: .seconds(0.5), scheduler: RunLoop.main)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pending = model.pendingAction,
               let pendingItem = model.item(for: pending.itemID) {
                ConfirmView(model: model, pending: pending, item: pendingItem)
                    .frame(minHeight: Self.listMinHeight)
            } else if let item = model.selectedItem {
                DetailView(model: model, item: item)
            } else if model.isReviewing {
                ReviewView(model: model)
            } else {
                StorageList(model: model)
            }
            OutcomeBanner(model: model).countsAroundList()
            Divider()
            FooterView(model: model).countsAroundList()
        }
        .frame(width: Self.width)
        .environment(\.listHeight, listHeight)
        .onPreferenceChange(HeightAroundList.self) { heightAroundList = $0 }
        .onReceive(Self.appsChanged) { _ in model.checkXcode() }
        // The panel's view outlives the window closing, so `onAppear` alone is
        // not a reliable sign that someone has just opened it.
        .onAppear { model.scanIfStale() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.scanIfStale()
        }
    }
}

// MARK: - Height

/// Adds up everything on screen that does not scroll.
private struct HeightAroundList: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

private struct ListHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = PanelView.listMinHeight
}

extension EnvironmentValues {
    /// The most a scrolling list may take without pushing the rest of the
    /// panel off the screen.
    var listHeight: CGFloat {
        get { self[ListHeightKey.self] }
        set { self[ListHeightKey.self] = newValue }
    }
}

extension View {
    func countsAroundList() -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: HeightAroundList.self, value: geometry.size.height)
        })
    }
}

// MARK: - Shared pieces

/// The way back from a screen. Escape does the same.
struct BackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                Text(title).font(.system(size: 12))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.link)
        .keyboardShortcut(.cancelAction)
    }
}

struct SectionLabel: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Highlights a full-width row under the pointer.
struct RowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct Row: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(
                    Color.primary.opacity(configuration.isPressed ? 0.12 : isHovering ? 0.07 : 0),
                    in: RoundedRectangle(cornerRadius: cornerRadius)
                )
                .onHover { isHovering = $0 }
        }
    }
}

extension DiskItem {
    var symbol: String {
        if isBase { return "square.stack.3d.up" }
        switch form {
        case .phone: return "iphone"
        case .tablet: return platform == .ios ? "ipad" : "ipad.landscape"
        case .foldable: return "rectangle.split.2x1"
        case .watch: return "applewatch"
        case .tv: return "tv"
        case .headset: return "eyeglasses"
        }
    }

    var lastUsedText: String {
        lastUsed.map { "Last opened \(Format.day($0))" } ?? "Never opened"
    }
}
