import SwiftUI
import UlnaCore

/// Liquid Glass that gives way to a plain opaque surface when Reduce Transparency is on, so chrome stays readable.
private struct UlnaGlassEffect<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.stroke(Color(nsColor: .separatorColor), lineWidth: 1))
        } else {
            content.glassEffect(glass, in: shape)
        }
    }
}

extension View {
    /// `glassEffect` with the Reduce Transparency fallback.
    func ulnaGlassEffect(_ glass: Glass = .regular, in shape: some Shape) -> some View {
        modifier(UlnaGlassEffect(glass: glass, shape: shape))
    }

    /// Standard Liquid Glass surface for Ulna chrome (palette, popovers, pills).
    func ulnaGlass(cornerRadius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false) -> some View {
        ulnaGlassEffect(.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
    }
}
