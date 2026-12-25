import SwiftUI
import SiltCore

struct DetailView: View {
    @ObservedObject var model: AppModel
    let item: DiskItem
    @Environment(\.listHeight) private var listHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.countsAroundList()
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if item.isBase {
                        dependents
                    } else {
                        chart
                        breakdown
                        foundation
                    }
                    actions
                }
                .padding(.bottom, 14)
            }
            .frame(minHeight: min(PanelView.listMinHeight - 60, listHeight), maxHeight: listHeight)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            BackButton(title: model.isReviewing ? "Probably not needed" : "All storage") {
                model.clearSelection()
            }

            Text(item.name)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(2)
                .padding(.top, 4)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text(Format.bytes(item.bytes))
                .font(.system(size: 32, weight: .semibold))
                .padding(.top, 2)

            growthLine
        }
        .padding(14)
    }

    private var subtitle: String {
        var parts = [item.detail]
        if item.isRunning {
            parts.append("running")
        } else if !item.isBase {
            parts.append(item.lastUsedText.lowercasedFirst)
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var growthLine: some View {
        if item.isBase {
            note("Fixed size. It was downloaded once and does not grow.")
        } else if let growth = model.growth(for: item) {
            Text(Format.change(growth.bytes, over: growth.seconds))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(model.isGrowingFast(item) ? Color.orange : .secondary)
        } else {
            note("Not enough scans yet to show growth")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
    }

    // MARK: - Runtimes and system images

    @ViewBuilder
    private var dependents: some View {
        let devices = model.dependents(of: item)
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(item.platform == .ios ? "Simulators that need it" : "Emulators that need it")
                .padding(.horizontal, 14)
                .padding(.bottom, 3)
            if !item.isUsageKnown {
                note(Inventory.unknownUsage(of: item, in: model.items))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
            } else if devices.isEmpty {
                note("None. Nothing stops working if you delete it.").padding(.horizontal, 14)
            }
            ForEach(devices) { device in
                ItemRow(
                    item: device,
                    detail: device.isRunning ? "Running" : device.lastUsedText,
                    trailing: device.isEmpty ? "Empty" : Format.bytes(device.bytes)
                ) { model.select(device) }
            }
        }
        .padding(.top, 14)
    }

    /// The other direction: what this device is built on.
    @ViewBuilder
    private var foundation: some View {
        if let base = model.base(of: item) {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel("Runs on")
                    .padding(.horizontal, 14)
                    .padding(.bottom, 3)
                ItemRow(item: base, detail: model.usage(of: base), trailing: Format.bytes(base.bytes)) {
                    model.select(base)
                }
            }
            .padding(.top, 14)
        }
    }

    // MARK: - Devices

    @ViewBuilder
    private var chart: some View {
        if let trend = model.trend(for: item, points: 60) {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Size over the last \(AppModel.growthDays) days")
                GrowthChart(points: trend, tint: model.isGrowingFast(item) ? .orange : .accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
        }
    }

    @ViewBuilder
    private var breakdown: some View {
        if model.isLoadingDetail || !model.detailEntries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionLabel("What is taking the space").padding(.bottom, 4)

                if model.detailEntries.isEmpty {
                    note("Measuring")
                } else {
                    ForEach(model.detailEntries) { entry in
                        HStack(spacing: 8) {
                            Text(entry.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Format.bytes(entry.bytes)).monospacedDigit()
                        }
                        .font(.system(size: 12))
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .help(entry.note ?? "")
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
        }
    }

    // MARK: - Actions

    private var nothingToOffer: String {
        if item.isBeingDeleted { return "It is already being deleted. That can take a few minutes." }
        if !item.isDeletable { return item.undeletableReason ?? "Xcode does not allow deleting this one" }
        if !item.isUsageKnown { return "Deleting is off until Silt can check what uses it" }
        return "Nothing to free up here"
    }

    /// Said once, for the action it matters most to.
    private var sharedNote: String? {
        model.detailActions.max { $0.staysShared < $1.staysShared }
            .flatMap { Actions.sharedNote(for: $0, on: item) }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel("Free up space")
                Spacer()
                if model.detailActions.count > 1 {
                    Text("Quickest to recover from first")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)

            if item.isRunning {
                RunningNotice(model: model, device: item, text: "\(item.name) is running")
                    .padding(.vertical, 4)
            }

            if model.detailActions.isEmpty {
                note(model.isLoadingDetail ? "Working out what is safe" : nothingToOffer)
            }

            if let text = sharedNote {
                note(text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            }

            ForEach(model.detailActions) { action in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title)
                            .font(.system(size: 13, weight: .medium))
                        Text("Frees \(Format.bytes(action.frees))")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                        Text((action.restore.loss == nil ? "" : "Cannot be undone. ") + action.restore.sentence)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 6)

                    Button("\(action.verb)…") { model.confirm(action, on: item) }
                        .controlSize(.regular)
                        // A rehearsal changes nothing, so a running device is
                        // no reason to stop someone from reading the command.
                        .disabled(model.activity != nil || (item.isRunning && !model.dryRun))
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
    }
}

/// Says a device is running and offers to shut it down. In a dry run there is
/// no button: it could only pretend, and leave the notice on screen.
struct RunningNotice: View {
    @ObservedObject var model: AppModel
    let device: DiskItem
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if !model.dryRun {
                Button(model.isStopping ? "Quitting…" : "Quit it") { model.stop(device) }
                    .controlSize(.small)
                    .disabled(model.isStopping || !DeviceControl.canStop(device))
            }
        }
    }
}
