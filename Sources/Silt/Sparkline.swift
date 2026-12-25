import SwiftUI
import SiltCore

/// Twelve-point trend line. The line stays recessive; only the end dot picks
/// up the growth colour, so a fast grower reads at a glance without the panel
/// turning into a wall of colour.
struct Sparkline: View {
    let points: [SizePoint]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let plotted = plot(in: geometry.size)
            ZStack {
                Path { $0.addLines(plotted) }
                    .stroke(
                        Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )

                if let last = plotted.last {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .position(last)
                }
            }
        }
        .frame(width: 48, height: 18)
        .accessibilityHidden(true)
    }

    /// Scaled between its own smallest and largest value: at this size only
    /// the shape is readable, and the figures sit right beside it.
    private func plot(in size: CGSize) -> [CGPoint] {
        let low = points.map(\.bytes).min() ?? 0
        let high = points.map(\.bytes).max() ?? 0
        let inset: CGFloat = 3
        return points.plotted(
            in: CGRect(x: 0, y: inset, width: size.width - inset, height: size.height - inset * 2),
            from: low, to: high
        )
    }
}

extension Array where Element == SizePoint {
    /// Places each point by when it was measured, not by its position in the
    /// list, so a gap between scans looks like a gap.
    func plotted(in rect: CGRect, from low: Int64, to high: Int64) -> [CGPoint] {
        guard count > 1, let first, let last else { return [] }
        let duration = Swift.max(1, last.date.timeIntervalSince(first.date))
        let span = Double(Swift.max(1, high - low))
        return map { point in
            let x = point.date.timeIntervalSince(first.date) / duration
            let y = Double(point.bytes - low) / span
            return CGPoint(x: rect.minX + rect.width * x, y: rect.maxY - rect.height * y)
        }
    }
}
