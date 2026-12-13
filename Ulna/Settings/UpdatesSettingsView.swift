import AppKit
import SwiftUI
import UlnaCore

/// The "Updates" tab: live Sparkle status, controls, and the latest GitHub release.
struct UpdatesSettingsView: View {
    @Bindable private var updater = UpdaterModel.shared
    private let api = GitHubAPI.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                controls
                latestRelease
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
        .frame(height: 580)
        .animation(reduceMotion ? nil : .snappy, value: updater.status)
        .task { await api.loadRelease() }
    }

    // MARK: Header

    private var header: some View {
        SettingsCard {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Ulna").font(.title2.weight(.semibold))
                    Text("Version \(AppInfo.version) (\(AppInfo.build))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    UpdateStatusLine(status: updater.status, canCheck: updater.canCheck) { updater.checkForUpdates() }
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            if case .downloading = updater.status { progress }
            if case .installing = updater.status { progress }
        }
    }

    private var progress: some View {
        ProgressView().progressViewStyle(.linear).transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: Controls

    private var controls: some View {
        SettingsCard {
            HStack {
                Button { updater.checkForUpdates() } label: {
                    Label("Check for Updates", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: updater.status == .checking && !reduceMotion)
                }
                .buttonStyle(.borderedProminent)
                .ulnaHoverLift()
                .disabled(!updater.canCheck || updater.isBusy)

                Button("Release Notes") { NSWorkspace.shared.open(ProjectLinks.latestRelease) }
                    .buttonStyle(.bordered)
                    .ulnaHoverLift()
                Spacer()
                LastChecked(date: updater.lastCheckDate)
            }
            if !updater.canCheck {
                Label("Update checks are off in development builds.", systemImage: "hammer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Toggle("Check automatically", isOn: $updater.automaticChecks)
                .disabled(!updater.canCheck)
            Toggle("Download and install automatically", isOn: $updater.automaticDownloads)
                .disabled(!updater.canCheck || !updater.automaticChecks)
            Text("Ulna looks at the newest GitHub release once a day. A newer, signed version is installed when you quit, so the next launch is up to date.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Latest release

    private var latestRelease: some View {
        SettingsCard(title: "Latest release") {
            Group {
                switch api.release {
                case .idle, .loading:
                    Skeleton(lines: 5)
                case .failed:
                    HStack {
                        Label("Couldn't reach GitHub.", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                        Spacer()
                        Button("Retry") { Task { await api.loadRelease(force: true) } }
                            .buttonStyle(.bordered).ulnaHoverLift()
                    }
                case .loaded(let release):
                    ReleaseBody(release: release)
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .snappy, value: api.release.value?.tagName)
        }
    }
}

private struct ReleaseBody: View {
    let release: GitHubReleaseInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(release.tagName)
                    .font(.callout.monospaced().weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: .capsule)
                if let date = release.publishedAt {
                    Text("Published \(date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let url = release.htmlURL {
                    Button("View on GitHub") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.ulnaHover).font(.caption).foregroundStyle(.tint)
                }
            }
            if let body = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
                ScrollView {
                    MarkdownNotes(markdown: body).padding(10)
                }
                .frame(maxHeight: 190)
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8))
            } else {
                Text("No release notes.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// "Last checked: 5 minutes ago", refreshed every 30 seconds.
private struct LastChecked: View {
    let date: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text("Last checked: \(RelativeTime.text(for: date, now: context.date))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
    }
}

/// The animated status line of the header card.
private struct UpdateStatusLine: View {
    let status: UpdateStatus
    let canCheck: Bool
    let retry: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            content
        }
        .font(.callout.weight(.medium))
        .id(key)
        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        .accessibilityElement(children: .combine)
    }

    private var key: String {
        switch status {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "upToDate"
        case .available(let ver): "available-\(ver)"
        case .downloading: "downloading"
        case .installing: "installing"
        case .readyToInstall: "ready"
        case .failed: "failed"
        }
    }

    @ViewBuilder private var content: some View {
        switch status {
        case .idle:
            if canCheck {
                Image(systemName: "clock").foregroundStyle(.secondary)
                Text("Ready to check for updates").foregroundStyle(.secondary)
            } else {
                Image(systemName: "hammer").foregroundStyle(.secondary)
                Text("Development build").foregroundStyle(.secondary)
            }
        case .checking:
            ProgressView().controlSize(.small)
            Text("Checking for updates…")
        case .upToDate:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .symbolEffect(.bounce, options: .nonRepeating, isActive: !reduceMotion)
            Text("You're up to date")
        case .available(let version):
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, options: .repeat(2), isActive: !reduceMotion)
            Text("Update available")
            Text(version)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(Color.accentColor, in: .capsule)
                .foregroundStyle(.white)
        case .downloading(let version):
            Image(systemName: "arrow.down.circle").symbolEffect(.pulse, isActive: !reduceMotion)
            Text(version.map { "Downloading \($0)…" } ?? "Downloading update…")
        case .installing(let version):
            Image(systemName: "gearshape.2").symbolEffect(.pulse, isActive: !reduceMotion)
            Text(version.map { "Preparing \($0)…" } ?? "Preparing update…")
        case .readyToInstall(let version):
            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            Text(version.map { "\($0) installs when you quit" } ?? "Installs when you quit")
        case .failed(let message):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).lineLimit(2).foregroundStyle(.secondary).font(.caption)
            Button("Retry", action: retry).buttonStyle(.bordered).controlSize(.small).ulnaHoverLift()
        }
    }
}
