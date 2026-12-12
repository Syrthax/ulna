import SwiftUI
import UlnaCore

/// A transient card in the top-right corner (run errors, for now).
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
    var symbol = "xmark.octagon.fill"
    var tint = Color.red
    /// Clicking the card opens this location.
    var location: RunErrorLocation?
}

/// The window's toasts, newest first. A few at most; older ones make room.
@MainActor
@Observable
final class ToastCenter {
    private(set) var toasts: [Toast] = []
    private let limit = 3

    func show(_ toast: Toast) {
        withAnimation(.snappy(duration: 0.3)) {
            toasts.insert(toast, at: 0)
            if toasts.count > limit { toasts.removeLast(toasts.count - limit) }
        }
    }

    func dismiss(_ id: Toast.ID) {
        withAnimation(.snappy(duration: 0.25)) { toasts.removeAll { $0.id == id } }
    }
}

/// The stack of toasts, top-right.
struct ToastStack: View {
    let center: ToastCenter
    let onOpen: (RunErrorLocation) -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 10) {
                ForEach(center.toasts) { toast in
                    ToastCard(toast: toast, onOpen: onOpen) { center.dismiss(toast.id) }
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        ))
                }
            }
        }
        .padding(.top, 10)
        .padding(.trailing, 14)
    }
}

/// One card: icon, title, message, ✕, a countdown bar. Hover pauses the countdown; swipe right dismisses.
private struct ToastCard: View {
    let toast: Toast
    let onOpen: (RunErrorLocation) -> Void
    let onDismiss: () -> Void

    @State private var remaining = Preferences.notificationSeconds
    @State private var isHovered = false
    @State private var dragOffset: CGFloat = 0
    @State private var isLeaving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let width: CGFloat = 340
    private let total = Preferences.notificationSeconds
    private let tick = 0.05

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: open) { content }
                .buttonStyle(.plain)
                .disabled(toast.location == nil)
                .accessibilityLabel("\(toast.title). \(toast.message)")
                .accessibilityHint(toast.location != nil ? "Opens the file at that line" : "")
            closeButton
                .padding(.top, 9)
                .padding(.trailing, 10)
        }
        .overlay(alignment: .bottom) { countdown }
        .frame(width: width)
        .contentShape(.rect(cornerRadius: 16))
        .ulnaGlassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        .offset(x: dragOffset)
        .opacity(1 - Double(min(max(dragOffset, 0) / width, 1)) * 0.8)
        .onHover { isHovered = $0 }
        .simultaneousGesture(swipe)
        .task(id: toast.id) { await runTimer() }
        .accessibilityAction(named: "Dismiss", leave)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: toast.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(toast.tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(toast.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(toast.message)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if toast.location != nil {
                    Text("Click to go to the line")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 20, height: 20) // room for ✕
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
    }

    private var closeButton: some View {
        Button(action: leave) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .frame(width: 20, height: 20)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(.quaternary.opacity(isHovered ? 1 : 0), in: .circle)
        .help("Dismiss")
        .accessibilityLabel("Dismiss notification")
    }

    private func open() {
        guard let location = toast.location, dragOffset == 0 else { return }
        onOpen(location)
        leave()
    }

    /// Thin bar along the bottom edge showing time left.
    private var countdown: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(toast.tint.opacity(0.55))
                .frame(width: proxy.size.width * CGFloat(max(remaining, 0) / max(total, 1)), height: 2.5)
                .animation(.linear(duration: tick), value: remaining)
        }
        .frame(height: 2.5)
        .padding(.horizontal, 14)
        .padding(.bottom, 3)
        .opacity(isHovered ? 0.35 : 1)
    }

    /// Follows the finger to the right (and resists to the left); far or fast enough → off it goes.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let x = value.translation.width
                dragOffset = x > 0 ? x : x / 6
            }
            .onEnded { value in
                if value.translation.width > 90 || value.predictedEndTranslation.width > 220 {
                    leave()
                } else {
                    withAnimation(.spring(duration: 0.35, bounce: 0.3)) { dragOffset = 0 }
                }
            }
    }

    private func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        if reduceMotion {
            onDismiss()
            return
        }
        withAnimation(.easeIn(duration: 0.18)) { dragOffset = width + 40 }
        Task {
            try? await Task.sleep(for: .milliseconds(170))
            onDismiss()
        }
    }

    private func runTimer() async {
        while remaining > 0 {
            try? await Task.sleep(for: .seconds(tick))
            if Task.isCancelled { return }
            if !isHovered && dragOffset == 0 { remaining -= tick }
        }
        leave()
    }
}
