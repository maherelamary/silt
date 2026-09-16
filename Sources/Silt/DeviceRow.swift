import SwiftUI
import SiltCore

struct DeviceRow: View {
    let item: DiskItem
    let trend: [Int64]?
    let growth: (bytes: Int64, days: Int)?
    let onSelect: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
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
                    Sparkline(values: trend, tint: tint)
                }

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.bytes(item.bytes))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()

                    if let growth, growth.bytes != 0 {
                        Text(Format.delta(growth.bytes))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                    } else if item.isOrphan {
                        Text("Unused")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.green)
                    }
                }
                .frame(width: 72, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(isHovering ? Color.primary.opacity(0.07) : Color.clear)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(item.orphanReason ?? item.path)
    }

    /// Anything gaining more than a gigabyte a week is worth flagging.
    private var tint: Color {
        guard let growth, growth.bytes > 0 else { return .secondary }
        let perWeek = Double(growth.bytes) / Double(max(1, growth.days)) * 7
        return perWeek > 1_000_000_000 ? .orange : .secondary
    }

    private var symbol: String {
        switch item.kind {
        case .simulator: return "iphone"
        case .emulator: return "ipad.landscape"
        case .runtime, .systemImage: return "square.stack.3d.up"
        }
    }
}
