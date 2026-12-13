import SwiftUI
import UlnaHost

/// Run & Debug: run or stop the active file, see the extension host's health, and read its output.
struct DebugSidebarView: View {
    let workspace: WorkspaceModel
    @Bindable var host: ExtensionHostModel

    var body: some View {
        List {
            Section("Run") { runSection }
            Section("Extension Host") { hostSection }
            if !host.extensions.isEmpty {
                Section("Loaded Extensions · \(host.extensions.count)") {
                    ForEach(host.extensions) { item in ExtensionStatusRow(item: item, status: host.extensionStatus[item.id]) }
                }
            }
            Section {
                if host.log.isEmpty {
                    Text("No output yet.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        Text(host.logText)
                            .font(.system(size: 10, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 180)
                }
            } header: {
                HStack {
                    Text("Output")
                    Spacer()
                    Button("Open in Editor", systemImage: "arrow.up.forward.square") {
                        if let file = host.exportLog() { workspace.open(file) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Open the host output in the editor")
                    .disabled(host.log.isEmpty)
                    Button("Clear", systemImage: "trash") { host.clearLog() }
                        .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Clear output")
                        .disabled(host.log.isEmpty)
                }
            }
            Section {
                Text("Step-through debugging (breakpoints, variables) needs debug adapters, which Ulna doesn’t run yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private var runSection: some View {
        let name = workspace.activeDocument?.url.lastPathComponent
        switch workspace.runner.phase {
        case .idle:
            Button { workspace.runActiveFile() } label: {
                Label(name.map { "Run \($0)" } ?? "Run File", systemImage: "play.fill").frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!workspace.canRunActiveFile)
            .ulnaHoverLift()
        case .checking:
            Label("Checking toolchain…", systemImage: "hourglass")
            Button("Cancel", systemImage: "stop.fill") { workspace.runner.stop() }
            .ulnaHoverLift()
        case .running:
            Label("Running…", systemImage: "play.circle.fill").foregroundStyle(.green)
            Button("Stop", systemImage: "stop.fill", role: .destructive) { workspace.runner.stop() }
            .ulnaHoverLift()
        }
    }

    @ViewBuilder private var hostSection: some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title)
            Spacer()
            Button("Restart", systemImage: "arrow.clockwise") { host.restart() }
                .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Restart the extension host")
        }
        if let problem = host.problem {
            Text(problem).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if !host.nodeVersion.isEmpty {
            Text("Node \(host.nodeVersion) · \(host.commands.count) commands").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch host.state {
        case .stopped: host.problem == nil ? "Not running (no extensions installed)" : "Not running"
        case .starting: "Starting…"
        case .running: "Running"
        case .restarting: "Crashed — restarting…"
        case .failed: "Stopped after repeated crashes"
        }
    }

    private var color: Color {
        switch host.state {
        case .running: .green
        case .starting, .restarting: .orange
        case .failed: .red
        case .stopped: .gray
        }
    }
}

private struct ExtensionStatusRow: View {
    let item: HostExtension
    let status: HostExtensionStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(item.displayName).lineLimit(1)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .help(status?.message ?? item.id)
    }

    private var detail: String {
        switch status?.state {
        case "active": "Active · v\(item.version)"
        case "activating": "Activating…"
        case "failed": "Failed: \(status?.message ?? "unknown error")"
        default: "Waiting for an activation event · v\(item.version)"
        }
    }

    private var color: Color {
        switch status?.state {
        case "active": .green
        case "activating": .orange
        case "failed": .red
        default: .gray
        }
    }
}
