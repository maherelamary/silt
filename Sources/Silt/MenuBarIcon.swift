import AppKit

/// The menu bar symbol: a gauge, after the dial on the app icon's scale.
///
/// Drawn here rather than loaded from a file because `swift run` has no bundle
/// to load one from. It is a template, so macOS colours it for a light or dark
/// menu bar.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let center = NSPoint(x: 9, y: 10)

            // Angles run clockwise from the right, because the image is
            // flipped: from lower left, over the top, to lower right.
            let dial = NSBezierPath()
            dial.appendArc(withCenter: center, radius: 7, startAngle: 145, endAngle: 35)
            stroke(dial)

            let needle = NSBezierPath()
            needle.move(to: center)
            needle.line(to: NSPoint(x: 12.2, y: 6.2))
            stroke(needle)
            NSBezierPath(ovalIn: NSRect(x: 7.4, y: 8.4, width: 3.2, height: 3.2)).fill()

            NSBezierPath(
                roundedRect: NSRect(x: 6, y: 14.5, width: 6, height: 1.5),
                xRadius: 0.75, yRadius: 0.75
            ).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Silt"
        return image
    }()

    private static func stroke(_ path: NSBezierPath) {
        path.lineWidth = 1.6
        path.lineCapStyle = .round
        path.stroke()
    }
}
