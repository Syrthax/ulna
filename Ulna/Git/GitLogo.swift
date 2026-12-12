import SwiftUI

/// The Git logo: a diamond with a branching commit graph. SF Symbols has no Git glyph.
struct GitLogo: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: (size.width - side) / 2 + x * side, y: (size.height - side) / 2 + y * side)
            }
            let line = side * 0.075
            // Diamond: a rounded square turned 45 degrees.
            let half = side * 0.46
            var diamond = Path(roundedRect: CGRect(x: -half * 0.72, y: -half * 0.72, width: half * 1.44, height: half * 1.44),
                               cornerRadius: side * 0.1)
            diamond = diamond.applying(CGAffineTransform(rotationAngle: .pi / 4))
                .applying(CGAffineTransform(translationX: point(0.5, 0.5).x, y: point(0.5, 0.5).y))
            context.stroke(diamond, with: .foreground, lineWidth: line)

            let top = point(0.40, 0.30), bottom = point(0.40, 0.70), side2 = point(0.64, 0.50)
            var graph = Path()
            graph.move(to: top)
            graph.addLine(to: bottom)
            graph.move(to: point(0.40, 0.46))
            graph.addQuadCurve(to: side2, control: point(0.40, 0.50))
            context.stroke(graph, with: .foreground, style: StrokeStyle(lineWidth: line, lineCap: .round))
            for node in [top, bottom, side2] {
                let radius = side * 0.075
                context.fill(Path(ellipseIn: CGRect(x: node.x - radius, y: node.y - radius, width: radius * 2, height: radius * 2)),
                             with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}
