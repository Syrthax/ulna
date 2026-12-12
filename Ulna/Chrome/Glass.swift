import SwiftUI
import UlnaCore

extension View {
    /// Standard Liquid Glass surface for Ulna chrome (palette, popovers, pills). The system handles
    /// Reduce Transparency and Increase Contrast for `glassEffect` automatically.
    func ulnaGlass(cornerRadius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false) -> some View {
        glassEffect(.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: cornerRadius))
    }
}
