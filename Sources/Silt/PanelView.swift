import SwiftUI
import AppKit
import SiltCore

struct PanelView: View {

    /// The scrolling region is pinned between these. The minimum matters as
    /// much as the maximum: without it the panel collapses to whatever the
    /// content happens to be, so folding the small items away made the whole
    /// window shrink. A steady height is easier to live with than one that
    /// jumps every scan.
    static let listMinHeight: CGFloat = 380
    static let listHeight: CGFloat = 520

    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pending = model.pendingAction,
               let pendingItem = model.item(for: pending.itemID) {
                ConfirmView(model: model, pending: pending, item: pendingItem)
                    .frame(minHeight: Self.listMinHeight)
            } else if let item = model.selectedItem {
                DetailView(model: model, item: item)
            } else {
                list
            }
            outcomeBanner
            Divider()
            footer
        }
        .frame(width: 400)
        .onAppear {
            if model.items.isEmpty { model.scan() }
        }
    }

    // MARK: - List

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if model.items.isEmpty {
                placeholder
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("iOS Simulators", platform: .ios)
                        section("Android Emulators", platform: .android)
                    }
                    .padding(.bottom, 8)
                }
                .frame(minHeight: Self.listMinHeight, maxHeight: Self.listHeight)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Simulators and emulators")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isScanning {
                    ProgressView().controlSize(.small)
                }
            }

            Text(Format.bytes(model.total))
                .font(.system(size: 40, weight: .semibold))

            if model.growthLast30Days > 0 {
                Label(
                    "\(Format.delta(model.growthLast30Days)) in the last 30 days",
                    systemImage: "arrow.up.right"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.orange)
            } else {
                Text("Growth appears once there are a few scans to compare")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            if model.reclaimable > 0 {
                reclaimBanner
            }
        }
        .padding(14)
    }

    private var reclaimBanner: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(Format.bytes(model.reclaimable)) in unused items")
                .font(.system(size: 13, weight: .semibold))
            Text("Nothing currently depends on these")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 2)
    }

    @ViewBuilder
    private func section(_ title: String, platform: Platform) -> some View {
        let rows = model.rows(for: platform)
        let isExpanded = model.expandedPlatforms.contains(platform)

        if !rows.shown.isEmpty {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Format.bytes(model.total(for: platform)))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 3)

            ForEach(rows.shown) { item in
                DeviceRow(
                    item: item,
                    trend: model.trend(for: item),
                    growth: model.growth(for: item),
                    onSelect: { model.select(item) }
                )
            }

            if rows.hiddenCount > 0 {
                foldRow(
                    platform,
                    label: "\(rows.hiddenCount) smaller items",
                    trailing: Format.bytes(rows.hiddenBytes),
                    symbol: "chevron.down"
                )
            } else if isExpanded {
                foldRow(platform, label: "Show less", trailing: "", symbol: "chevron.up")
            }
        }
    }

    private func foldRow(_ platform: Platform, label: String, trailing: String, symbol: String) -> some View {
        Button {
            model.toggleExpansion(platform)
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                if !trailing.isEmpty {
                    Text(trailing)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .contentShape(Rectangle())
            .padding(.leading, 40)
            .padding(.trailing, 14)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            if model.isScanning {
                ProgressView().controlSize(.small)
                Text("Scanning simulators and emulators")
            } else {
                Text("No simulators or emulators found")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: Self.listMinHeight)
    }

    // MARK: - Outcome

    /// Sits above the footer rather than inside a screen, so a message about a
    /// deleted item survives the navigation back to the list.
    @ViewBuilder
    private var outcomeBanner: some View {
        if let outcome = model.outcome {
            Divider()
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(for: outcome))
                    .font(.system(size: 12))
                    .foregroundStyle(tint(for: outcome))

                Text(outcome.message)
                    .font(.system(size: 11, design: message(outcome)))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                Button {
                    model.dismissOutcome()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }

    private func symbol(for outcome: AppModel.Outcome) -> String {
        switch outcome {
        case .rehearsed: return "text.viewfinder"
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
    private func message(_ outcome: AppModel.Outcome) -> Font.Design {
        if case .rehearsed = outcome { return .monospaced }
        return .default
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(model.lastScan.map { "Scanned " + Format.relativeTime(since: $0) } ?? "Not scanned yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                Spacer()

                Button("Rescan") { model.scan() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .disabled(model.isScanning)

                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }

            HStack(spacing: 8) {
                Toggle("Dry run", isOn: $model.dryRun)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))

                if model.dryRun {
                    Text("nothing is deleted")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } else {
                    Text("actions are live")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                }

                Spacer()

                if LoginItem.isAvailable {
                    Toggle("Open at login", isOn: $model.opensAtLogin)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
