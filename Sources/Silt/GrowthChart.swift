import SwiftUI
import AppKit

/// One series, so no legend — the caption above says what is plotted.
struct GrowthChart: View {
    let values: [Int64]
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let points = plot(in: geometry.size)
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geometry.size.height - 0.5))
                    path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height - 0.5))
                }
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)

                Path { path in
                    guard let first = points.first, let last = points.last else { return }
                    path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                    for point in points { path.addLine(to: point) }
                    path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                    path.closeSubpath()
                }
                .fill(tint.opacity(0.12))

                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                if let last = points.last {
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

    private func plot(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }

        let minimum = values.min() ?? 0
        let maximum = values.max() ?? 0
        let span = max(Int64(1), maximum - minimum)

        let topInset: CGFloat = 6
        let usableHeight = max(1, size.height - topInset - 2)
        let usableWidth = max(1, size.width - 6)

        return values.enumerated().map { index, value in
            let x = usableWidth * CGFloat(index) / CGFloat(values.count - 1)
            let ratio = CGFloat(value - minimum) / CGFloat(span)
            return CGPoint(x: x, y: topInset + usableHeight * (1 - ratio))
        }
    }
}
