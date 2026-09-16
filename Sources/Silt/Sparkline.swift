import SwiftUI

/// Twelve-point trend line. The line stays recessive; only the end dot picks
/// up the growth colour, so a fast grower reads at a glance without the panel
/// turning into a wall of colour.
struct Sparkline: View {
    let values: [Int64]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let plotted = plot(in: geometry.size)
            ZStack {
                Path { path in
                    guard let first = plotted.first else { return }
                    path.move(to: first)
                    for point in plotted.dropFirst() { path.addLine(to: point) }
                }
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
    }

    private func plot(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }

        let minimum = values.min() ?? 0
        let maximum = values.max() ?? 0
        let span = max(Int64(1), maximum - minimum)

        let inset: CGFloat = 3
        let usableHeight = max(1, size.height - inset * 2)
        let usableWidth = max(1, size.width - inset)

        return values.enumerated().map { index, value in
            let x = usableWidth * CGFloat(index) / CGFloat(values.count - 1)
            let ratio = CGFloat(value - minimum) / CGFloat(span)
            return CGPoint(x: x, y: inset + usableHeight * (1 - ratio))
        }
    }
}
