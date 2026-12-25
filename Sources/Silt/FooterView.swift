import SwiftUI
import AppKit
import SiltCore

struct FooterView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.scan() } label: {
                HStack(spacing: 6) {
                    // Redrawn on a timer so "just now" does not outstay its welcome.
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(status(now: context.date))
                    }
                    if model.isScanning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r")
            .disabled(model.isScanning)
            .help("Scan again")

            Spacer()

            modeBadge

            Menu {
                Toggle("Dry run (nothing is deleted)", isOn: $model.dryRun)
                    .disabled(model.isBusy)
                if LoginItem.isAvailable {
                    Toggle("Open at login", isOn: $model.opensAtLogin)
                }
                Divider()
                Button(model.activity == nil ? "Quit Silt" : "Quit Silt when this is done") {
                    model.whenIdle { NSApplication.shared.terminate(nil) }
                }
                .keyboardShortcut("q")
            } label: {
                // Named here as well as on the menu: once the footer redraws,
                // the menu takes the image's own name, "Gear Shape".
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .accessibilityLabel("Settings")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.leading, 4)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func status(now: Date) -> String {
        if model.isScanning { return "Scanning" }
        return model.lastScan.map { "Scanned " + Format.relativeTime(since: $0, now: now) } ?? "Not scanned yet"
    }

    /// Always visible, because whether a delete button is real is the one
    /// setting you must never have to go looking for.
    private var modeBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: model.dryRun ? "eye" : "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(model.dryRun ? "Dry run" : "Deleting is on")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(model.dryRun ? Color.secondary : .orange)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((model.dryRun ? Color.primary : .orange).opacity(model.dryRun ? 0.08 : 0.16), in: Capsule())
        .help(model.dryRun
              ? "Actions show their command and change nothing. Turn this off in Settings."
              : "Actions really run. Dry run comes back on when Silt restarts.")
    }
}

/// Sits above the footer rather than inside a screen, so a message about a
/// deleted item survives the navigation back to the list.
struct OutcomeBanner: View {
    @ObservedObject var model: AppModel

    /// Nine and a half lines. Longer messages scroll, and the line cut in half
    /// is what shows that there is more.
    private static let maximumTextHeight: CGFloat = 133

    @State private var textHeight: CGFloat = 0

    var body: some View {
        if let activity = model.activity {
            Divider()
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(activity)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        } else if let outcome = model.outcome {
            Divider()
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(for: outcome))
                    .font(.system(size: 12))
                    .foregroundStyle(tint(for: outcome))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    if case .rehearsed(let commands) = outcome {
                        Text(rehearsalTitle(commands))
                            .font(.system(size: 11, weight: .medium))
                    }
                    // Never cut short: the last command is the one that
                    // deletes something.
                    ScrollView {
                        Text(outcome.message)
                            .font(.system(size: 11, design: design(outcome)))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GeometryReader { geometry in
                                Color.clear
                                    .onAppear { textHeight = geometry.size.height }
                                    .onChange(of: geometry.size.height) { textHeight = $0 }
                            })
                    }
                    .frame(height: min(textHeight, Self.maximumTextHeight))
                }

                Spacer(minLength: 4)

                Button { model.dismissOutcome() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }

    /// The count shows there is more when the list has to scroll.
    private func rehearsalTitle(_ commands: String) -> String {
        let count = commands.split(separator: "\n").count
        return "Nothing was changed. This would run" + (count > 1 ? " \(count) commands:" : ":")
    }

    private func symbol(for outcome: AppModel.Outcome) -> String {
        switch outcome {
        case .rehearsed: return "eye"
        case .completed: return "checkmark.circle.fill"
        case .failed:    return "exclamationmark.triangle.fill"
        }
    }

    private func tint(for outcome: AppModel.Outcome) -> Color {
        switch outcome {
        case .rehearsed: return .secondary
        case .completed: return .green
        case .failed:    return .orange
        }
    }

    /// The rehearsed command is literal text worth reading character by
    /// character; the other two are prose.
    private func design(_ outcome: AppModel.Outcome) -> Font.Design {
        if case .rehearsed = outcome { return .monospaced }
        return .default
    }
}
