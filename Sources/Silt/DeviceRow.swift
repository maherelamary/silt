import SwiftUI
import SiltCore

/// A simulator or emulator in the main list.
struct DeviceRow: View {
    let item: DiskItem
    let trend: [SizePoint]?
    let growth: SizeChange?
    let isGrowingFast: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 5) {
                        if item.isRunning {
                            Circle().fill(Color.green).frame(width: 5, height: 5)
                            Text("Running")
                        }
                        Text(item.detail)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                if let trend {
                    Sparkline(points: trend, tint: tint)
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.bytes(item.bytes))
                        .font(.system(size: 13, weight: .medium))
                    if let growth, growth.bytes != 0 {
                        Text(Format.delta(growth.bytes))
                            .font(.system(size: 11))
                            .foregroundStyle(tint)
                    }
                }
                .monospacedDigit()
                .frame(width: 72, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .buttonStyle(RowButtonStyle())
        .help(hint)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(spoken)
        .accessibilityAction { onSelect() }
    }

    private var tint: Color { isGrowingFast ? .orange : .secondary }

    private var hint: String {
        if let reason = item.orphanReason { return reason }
        guard isGrowingFast, let growth else { return item.lastUsedText }
        let weekly = Int64(Double(growth.bytes) / Double(growth.days) * 7)
        return "Growing by about \(Format.bytes(weekly)) a week"
    }

    private var spoken: String {
        var parts = [item.name, item.detail, Format.bytes(item.bytes)]
        if item.isRunning { parts.append("running") }
        if let growth, growth.bytes != 0 {
            parts.append(Format.change(growth.bytes, over: growth.seconds).lowercasedFirst)
        }
        return parts.joined(separator: ", ")
    }
}

/// A plainer row for lists of related items, away from the main screen.
struct ItemRow: View {
    let item: DiskItem
    let detail: String
    let trailing: String
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(trailing)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .buttonStyle(RowButtonStyle())
    }
}
