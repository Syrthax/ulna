import SwiftUI

// One hover/press language for every clickable thing in Ulna, so buttons feel the same in the sidebar, the status
// bar, sheets and Settings:
//   hover    a soft rounded highlight fades in (0.12 s)
//   press    the highlight deepens and the label shrinks slightly
//   disabled dimmed, no highlight
// Everything honours Reduce Motion (no scaling, no animation) and the enabled state.

/// Replaces `.plain` / `.borderless` buttons. `inset` pads the label so the highlight has room around icons.
struct UlnaHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 6
    var inset: CGFloat = 0
    var circular = false

    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(configuration: configuration, cornerRadius: cornerRadius, inset: inset, circular: circular)
    }

    struct HoverLabel: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let inset: CGFloat
        let circular: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: circular ? 100 : cornerRadius, style: .continuous)
            configuration.label
                .padding(inset)
                .background { shape.fill(Color.primary.opacity(fill)) }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
                .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: configuration.isPressed)
        }

        private var fill: Double {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return 0.16 }
            return hovering ? 0.09 : 0
        }
    }
}

extension ButtonStyle where Self == UlnaHoverButtonStyle {
    /// Text or mixed labels: a highlight hugging the label.
    static var ulnaHover: UlnaHoverButtonStyle { UlnaHoverButtonStyle() }
    /// Icon-only buttons: a padded rounded square that turns circular for `circular`.
    static func ulnaIcon(inset: CGFloat = 5, cornerRadius: CGFloat = 6, circular: Bool = false) -> UlnaHoverButtonStyle {
        UlnaHoverButtonStyle(cornerRadius: cornerRadius, inset: inset, circular: circular)
    }
}

extension View {
    /// The same highlight for things that aren't `Button`s (rows with `onTapGesture`, custom controls).
    func ulnaHoverHighlight(cornerRadius: CGFloat = 6) -> some View { modifier(HoverHighlight(cornerRadius: cornerRadius)) }

    /// For bordered / prominent / system-styled buttons, which already draw their own chrome: a small brightness lift
    /// and a hair of scale on hover so they respond to the pointer like everything else.
    func ulnaHoverLift() -> some View { modifier(HoverLift()) }
}

private struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(hovering && isEnabled ? 0.09 : 0))
            }
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    }
}

private struct HoverLift: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let active = hovering && isEnabled
        content
            .brightness(active ? 0.06 : 0)
            .scaleEffect(active && !reduceMotion ? 1.02 : 1)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
