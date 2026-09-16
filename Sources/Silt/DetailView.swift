import SwiftUI
import SiltCore

struct DetailView: View {
    @ObservedObject var model: AppModel
    let item: DiskItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    chart
                    breakdown
                    actions
                }
                .padding(.bottom, 12)
            }
            .frame(minHeight: PanelView.listMinHeight - 60, maxHeight: PanelView.listHeight - 60)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                model.clearSelection()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    Text("All devices").font(.system(size: 12))
                }
            }
            .buttonStyle(.link)

            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 2)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text(Format.bytes(item.bytes))
                .font(.system(size: 36, weight: .semibold))
                .padding(.top, 4)

            if let growth = model.growth(for: item), growth.bytes != 0 {
                Label(
                    "\(Format.delta(growth.bytes)) in the last \(growth.days) days",
                    systemImage: growth.bytes > 0 ? "arrow.up.right" : "arrow.down.right"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(growth.bytes > 0 ? Color.orange : Color.green)
            } else {
                Text("Not enough scans yet to show growth")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
    }

    private var subtitle: String {
        var parts = [item.detail]
        if item.isRunning { parts.append("Running") }
        if let reason = item.orphanReason { parts.append(reason) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Sections

    @ViewBuilder
    private var chart: some View {
        if let trend = model.trend(for: item) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Size across the last \(trend.count) scans")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                GrowthChart(values: trend, tint: .orange)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
        }
    }

    @ViewBuilder
    private var breakdown: some View {
        if model.isLoadingDetail || !model.detailEntries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("What is taking the space")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 5)

                if model.isLoadingDetail {
                    Text("Measuring")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(model.detailEntries) { entry in
                        HStack(spacing: 8) {
                            Text(entry.name)
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Text(Format.bytes(entry.bytes))
                                .font(.system(size: 12))
                                .monospacedDigit()
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
        }
    }

    @ViewBuilder
    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reset options")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("cheapest to undo first")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(.bottom, 5)

            if item.isRunning {
                HStack(spacing: 8) {
                    Text("\(item.name) is running.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Spacer(minLength: 4)
                    Button(model.isStopping ? "Quitting…" : "Quit it") {
                        model.stop(item)
                    }
                    .controlSize(.small)
                    .disabled(model.isStopping || !DeviceControl.canStop(item))
                }
                .padding(.bottom, 6)
            }

            if model.detailActions.isEmpty {
                Text(model.isLoadingDetail ? "Working out what is safe" : "Nothing to reset here")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }

            ForEach(model.detailActions) { action in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title)
                            .font(.system(size: 13, weight: .medium))
                        Text("\(action.restore.summary), \(Format.duration(minutes: action.restore.approximateMinutes))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 6)

                    Text(Format.bytes(action.frees))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.green)

                    Button(action.isDestructive ? "Delete" : "Run") {
                        model.confirm(action, on: item)
                    }
                    .controlSize(.small)
                    .disabled(item.isRunning)
                }
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
    }
}
