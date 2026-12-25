import SwiftUI
import SiltCore

/// The last step before anything is touched.
///
/// This is shown whether or not dry run is on, with the same checks. The only
/// difference is that a live run waits for a running device to be shut down,
/// while a rehearsal just lists that as one of the commands.
struct ConfirmView: View {
    @ObservedObject var model: AppModel
    let pending: AppModel.PendingAction
    /// Resolved by the panel from the current scan, so stopping the device
    /// from inside this sheet updates what the sheet says about it.
    let item: DiskItem

    private var action: CleanupAction { pending.action }

    private var affected: [DiskItem] {
        action.removesItem ? model.dependents(of: item) : []
    }

    private var blockers: [DiskItem] {
        Actions.blockers(for: action, on: item, in: model.items)
    }

    private var isBlocked: Bool {
        guard !model.dryRun else { return false }
        return !item.isUsageKnown || sharedFolderNote != nil || !blockers.isEmpty
            || (item.kind == .runtime && pending.xcode != .closed)
    }

    private var sharedFolderNote: String? { Inventory.sharedFolderNote(of: item, in: model.items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(action.title)?")
                    .font(.system(size: 15, weight: .semibold))
                Text(item.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(alignment: .leading, spacing: 9) {
                if let loss = action.restore.loss { row(.bad, loss) }
                consequences
                runningState
                if item.kind == .runtime { xcodeState }
                if let warning = Actions.startWarning(for: action, free: DiskUsage.free(atPath: item.path)) {
                    row(.bad, warning)
                }
                row(action.restore.loss == nil ? .undo : .next, action.restore.sentence)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Frees")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(Format.bytes(action.frees))
                        .font(.system(size: 19, weight: .semibold))
                        .monospacedDigit()
                }
                if let text = Actions.sharedNote(for: action, on: item) {
                    Text(text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .combine)

            if model.dryRun {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "eye").accessibilityHidden(true)
                    Text("Dry run is on, so this shows the command and changes nothing. Turn it off in Settings below.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 9) {
                Spacer()
                Button("Cancel") { model.cancelPendingAction() }
                    .keyboardShortcut(.cancelAction)

                Button(model.dryRun ? "Show command" : action.verb) {
                    model.commitPendingAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(model.dryRun ? .accentColor : .red)
                .disabled(isBlocked)
            }
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Checks

    /// What stops working. Deleting a runtime or system image takes down every
    /// device built on it, and that has to be said before the button is.
    @ViewBuilder
    private var consequences: some View {
        if item.isBase {
            if !item.isUsageKnown {
                row(.bad, Inventory.unknownUsage(of: item, in: model.items))
            } else if affected.isEmpty {
                row(.good, item.orphanReason ?? "Nothing uses it")
            } else if Inventory.hasAlternative(to: item, in: model.items) {
                row(.good, "Another build of it stays installed for \(Inventory.names(of: affected))")
            } else {
                row(.bad, "Stops working until you download it again: \(Inventory.names(of: affected))")
            }
        } else if let reason = item.orphanReason {
            row(.good, reason)
        } else if let sharedFolderNote {
            row(.bad, sharedFolderNote)
        }
    }

    @ViewBuilder
    private var runningState: some View {
        if blockers.isEmpty {
            if !item.isBase {
                row(.good, "\(item.name) is not running")
            } else if !affected.isEmpty {
                row(.good, "None of them are running")
            }
        } else {
            ForEach(blockers) { device in
                RunningNotice(
                    model: model,
                    device: device,
                    text: device.id == item.id ? "\(device.name) is running" : "\(device.name) is running on it"
                )
            }
        }
    }

    @ViewBuilder
    private var xcodeState: some View {
        switch pending.xcode {
        case .open:     row(.bad, "Xcode is running. Quit it first.")
        case .closed:   row(.good, "Xcode is not running")
        case .checking: row(.pending, "Checking whether Xcode is running")
        case .unknown:  row(.bad, "Could not check whether Xcode is running. Cancel and try again.")
        }
    }

    private enum Mark { case good, bad, pending, undo, next }

    @ViewBuilder
    private func row(_ mark: Mark, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                switch mark {
                case .good:    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                case .bad:     Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.orange)
                case .pending: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                case .undo:    Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(.secondary)
                case .next:    Image(systemName: "arrow.forward.circle.fill").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 13))
            .accessibilityHidden(true)

            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(mark == .pending ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
