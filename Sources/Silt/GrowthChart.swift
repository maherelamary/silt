import SwiftUI
import AppKit
import SiltCore

/// One series, so no legend — the caption above says what is plotted. The
/// filled area starts at zero, so half the height means half the size.
struct GrowthChart: View {
    let points: [SizePoint]
    let tint: Color

    private var peak: Int64 { points.map(\.bytes).max() ?? 0 }

    var body: some View {
        VStack(spacing: 4) {
            plot
            HStack {
                if let first = points.first, let last = points.last {
                    Text(Format.day(first.date))
                    Spacer()
                    Text("Peak \(Format.bytes(peak))").monospacedDigit()
                    Spacer()
                    Text(Format.day(last.date).capitalized)
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var plot: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let line = points.plotted(
                in: CGRect(x: 0, y: 6, width: size.width - 5, height: size.height - 7),
                from: 0, to: peak
            )
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height - 0.5))
                    path.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                }
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)

                Path { path in
                    guard let first = line.first, let last = line.last else { return }
                    path.move(to: CGPoint(x: first.x, y: size.height))
                    line.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: last.x, y: size.height))
                    path.closeSubpath()
                }
                .fill(tint.opacity(0.12))

                Path { $0.addLines(line) }
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                if let last = line.last {
                    Circle()
                        .fill(tint)
                        .overlay(Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 2))
                        .frame(width: 9, height: 9)
                        .position(last)
                }
            }
        }
        .frame(height: 64)
    }

    private var spoken: String {
        guard let first = points.first, let last = points.last else { return "" }
        return "From \(Format.bytes(first.bytes)) on \(Format.day(first.date)) to \(Format.bytes(last.bytes)), peaking at \(Format.bytes(peak))"
    }
}
