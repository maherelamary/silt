import SwiftUI
import SiltCore

/// The main screen. Devices come first, because they are what grows and what
/// you reset. Runtimes and system images sit apart in their own group: they
/// are downloads the devices run on, not devices.
struct StorageList: View {
    @ObservedObject var model: AppModel
    @Environment(\.listHeight) private var listHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.countsAroundList()
            Divider()

            if model.items.isEmpty {
                placeholder
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section(.ios)
                        if model.total(for: .ios) > 0, model.total(for: .android) > 0 {
                            Divider().padding(.top, 12)
                        }
                        section(.android)
                    }
                    .padding(.bottom, 12)
                }
                .frame(minHeight: min(PanelView.listMinHeight, listHeight), maxHeight: listHeight)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Format.bytes(model.total))
                .font(.system(size: 36, weight: .semibold))
                .accessibilityLabel("Simulators and emulators use \(Format.bytes(model.total))")

            if let change = model.netChange {
                Text(Format.change(change.bytes, over: change.seconds))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(change.bytes >= 50_000_000 ? Color.orange : .secondary)
            } else {
                Text("Growth appears once there are a few scans to compare")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if model.baseTotal > 0 {
                Text("\(Format.bytes(model.deviceTotal)) in devices, \(Format.bytes(model.baseTotal)) in runtimes and system images")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if !model.items.isEmpty, let note = model.unreadNote {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
            }

            suggestionBanner
        }
        .padding(14)
    }

    @ViewBuilder
    private var suggestionBanner: some View {
        let suggestions = model.suggestions
        if let first = suggestions.first {
            Button { model.openReview() } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("You may not need \(Format.bytes(suggestions.reduce(0) { $0 + $1.item.bytes })) of this")
                            .font(.system(size: 12, weight: .semibold))
                        Text(suggestions.count == 1
                             ? "\(first.item.name): \(first.reason.lowercasedFirst)"
                             : "\(suggestions.count) items look unused")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Text("Review")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(10)
                .contentShape(Rectangle())
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .padding(.top, 7)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            if model.isScanning {
                ProgressView().controlSize(.small)
                Text("Scanning simulators and emulators")
            } else {
                Text(model.unreadNote ?? "No simulators or emulators found")
                    .multilineTextAlignment(.center)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: PanelView.listMinHeight)
    }

    // MARK: - Sections

    @ViewBuilder
    private func section(_ platform: Platform) -> some View {
        let devices = model.devices(for: platform)
        let bases = model.bases(for: platform)

        if !devices.shown.isEmpty || !bases.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(title(platform, bases: bases))
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(Format.bytes(model.total(for: platform)))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)

            if !devices.shown.isEmpty {
                HStack {
                    Text(platform == .ios ? "Simulators" : "Emulators")
                    Spacer()
                    if devices.shown.contains(where: { model.growth(for: $0) != nil }) {
                        Text("\(AppModel.growthDays)-day change")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 7)
                .padding(.bottom, 2)

                ForEach(devices.shown) { item in
                    DeviceRow(
                        item: item,
                        trend: model.trend(for: item),
                        growth: model.growth(for: item),
                        isGrowingFast: model.isGrowingFast(item),
                        onSelect: { model.select(item) }
                    )
                }

                if !devices.folded.isEmpty { foldRow(platform, devices) }
            }

            if !bases.isEmpty { baseGroup(platform, bases) }
        }
    }

    /// watchOS, tvOS and visionOS simulators arrive through the same tool.
    private func title(_ platform: Platform, bases: [DiskItem]) -> String {
        guard platform == .ios else { return "Android" }
        return bases.allSatisfy { $0.name.hasPrefix("iOS") } ? "iOS" : "Apple"
    }

    private func foldRow(_ platform: Platform, _ devices: AppModel.DeviceRows) -> some View {
        let isExpanded = model.expandedPlatforms.contains(platform)
        return Button { model.toggleExpansion(platform) } label: {
            HStack(spacing: 5) {
                Text(isExpanded ? "Show less" : devices.foldedLabel)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                Spacer()
                if !isExpanded {
                    Text(Format.bytes(devices.folded.reduce(0) { $0 + $1.bytes }))
                        .monospacedDigit()
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 40)
            .padding(.trailing, 14)
            .padding(.vertical, 6)
        }
        .buttonStyle(RowButtonStyle())
    }

    private func baseGroup(_ platform: Platform, _ bases: [DiskItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 10))
                Text(platform == .ios ? "Runtimes" : "System images")
                Spacer()
                Text(Format.bytes(bases.reduce(0) { $0 + $1.bytes })).monospacedDigit()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.bottom, 2)

            ForEach(bases) { item in
                Button { model.select(item) } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(model.usage(of: item))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text(Format.bytes(item.bytes))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .buttonStyle(RowButtonStyle(cornerRadius: 6))
                .help(item.path)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 10)
        .padding(.top, 7)
    }
}

/// Everything that looks unused, in one place.
struct ReviewView: View {
    @ObservedObject var model: AppModel
    @Environment(\.listHeight) private var listHeight

    var body: some View {
        let suggestions = model.suggestions
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                BackButton(title: "All storage") { model.closeReview() }
                Text("Probably not needed")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.top, 4)
                Text("\(Format.bytes(suggestions.reduce(0) { $0 + $1.item.bytes })) in \(suggestions.count == 1 ? "1 item" : "\(suggestions.count) items"). Open one to see what deleting it would cost.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .countsAroundList()
            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(suggestions) { suggestion in
                        ItemRow(item: suggestion.item, detail: suggestion.reason, trailing: Format.bytes(suggestion.item.bytes)) {
                            model.select(suggestion.item)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(minHeight: min(PanelView.listMinHeight, listHeight), maxHeight: listHeight)
        }
    }
}
