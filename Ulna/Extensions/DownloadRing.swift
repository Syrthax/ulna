import SwiftUI

/// iOS-style download control: a ring that fills as the file arrives, with a square in the middle that pauses.
/// While paused the square becomes a play triangle that resumes.
struct DownloadRing: View {
    let state: DownloadState
    var size: CGFloat = 26
    let toggle: () -> Void
    let cancel: () -> Void
    /// `.increased` when the row is selected: the accent colour is then the background, so draw in white.
    @Environment(\.backgroundProminence) private var prominence

    private var tint: Color { prominence == .increased ? .white : .accentColor }
    private var line: CGFloat { max(2, size * 0.1) }
    /// A sliver is always visible so a starting download doesn't look idle.
    private var shown: Double { max(state.progress ?? 0.08, 0.04) }

    var body: some View {
        Button(action: toggle) {
            ZStack {
                Circle().stroke((prominence == .increased ? Color.white : Color.secondary).opacity(0.35), lineWidth: line)
                Circle()
                    .trim(from: 0, to: shown)
                    .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth(duration: 0.25), value: shown)
                if state.isInstalling {
                    ProgressView().controlSize(.mini)
                } else if state.isPaused {
                    Image(systemName: "play.fill")
                        .font(.system(size: size * 0.36))
                        .foregroundStyle(tint)
                        .offset(x: size * 0.03)
                } else {
                    RoundedRectangle(cornerRadius: size * 0.06)
                        .fill(tint)
                        .frame(width: size * 0.32, height: size * 0.32)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.ulnaIcon(inset: 2, circular: true))
        .disabled(state.isInstalling)
        .contextMenu { Button("Cancel Download", role: .destructive, action: cancel) }
        .help(state.isInstalling ? "Installing…" : state.isPaused ? "Resume download" : "Pause download")
        .accessibilityLabel(state.isPaused ? "Resume download" : "Pause download")
        .accessibilityValue(state.progress.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}
