import SwiftUI
import SiltCore

/// The last step before anything is touched.
///
/// This is shown whether or not dry run is on. Dry run gates the effect, not
/// the process — so the rehearsal walks exactly the same path as the real
/// thing, and nothing about the flow changes on the day you turn it off.
struct ConfirmView: View {
    @ObservedObject var model: AppModel
    let pending: AppModel.PendingAction
    /// Resolved by the panel from the current scan, so stopping the device
    /// from inside this sheet updates what the sheet says about it.
    let item: DiskItem

    private var action: CleanupAction { pending.action }

    private var isBlocked: Bool {
        item.isRunning || (item.kind == .runtime && pending.xcodeIsRunning == true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(action.title)?")
                    .font(.system(size: 14, weight: .semibold))
                Text(item.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(alignment: .leading, spacing: 9) {
                if item.isRunning {
                    HStack(alignment: .top, spacing: 8) {
                        row(.bad, "\(item.name) is running")
                        Spacer(minLength: 4)
                        Button(model.isStopping ? "Quitting…" : "Quit it") {
                            model.stop(item)
                        }
                        .controlSize(.small)
                        .disabled(model.isStopping || !DeviceControl.canStop(item))
                    }
                } else {
                    row(.good, "\(item.name) is not running")
                }

                if item.kind == .runtime {
                    switch pending.xcodeIsRunning {
                    case .some(true):  row(.bad, "Xcode is running — quit it first")
                    case .some(false): row(.good, "Xcode is not running")
                    case .none:        row(.pending, "Checking whether Xcode is running")
                    }
                }

                if let reason = item.orphanReason {
                    row(.good, reason)
                }

                row(.cost, "Getting it back: \(action.restore.summary), \(Format.duration(minutes: action.restore.approximateMinutes))")
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Frees")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text(Format.bytes(action.frees))
                    .font(.system(size: 19, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.green)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))

            if model.dryRun {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                    Text("Dry run is on. Confirming shows the command instead of running it.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 9) {
                Spacer()
                Button("Cancel") { model.cancelPendingAction() }
                    .keyboardShortcut(.cancelAction)

                Button(action.isDestructive ? "Delete" : "Run") {
                    model.commitPendingAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(action.isDestructive ? .red : .accentColor)
                .disabled(isBlocked)
            }
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Check rows

    private enum Mark { case good, bad, pending, cost }

    @ViewBuilder
    private func row(_ mark: Mark, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Group {
                switch mark {
                case .good:    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                case .bad:     Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
                case .pending: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
                case .cost:    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.orange)
                }
            }
            .font(.system(size: 13))

            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(mark == .pending ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
