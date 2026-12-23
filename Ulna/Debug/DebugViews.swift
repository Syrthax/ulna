import SwiftUI
import UlnaCore
import UlnaLSP

/// Sidebar sections for step-through debugging: start, call stack, variables, breakpoints and the console.
struct DebugSessionSections: View {
    let workspace: WorkspaceModel
    @Bindable var debug: DebugModel

    var body: some View {
        Section("Debug") { startRow }
        if debug.state.isStopped {
            Section("Call Stack") {
                ForEach(debug.frames) { frame in
                    Button { Task { await debug.select(frame) } } label: { FrameRow(frame: frame, selected: frame.id == debug.selectedFrameID) }
                        .buttonStyle(.plain)
                }
            }
            Section("Variables") {
                if debug.scopes.isEmpty {
                    Text("No variables here.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(debug.scopes) { scope in VariableNode(variable: scope, debug: debug, depth: 0) }
            }
        }
        if !debug.breakpoints.isEmpty {
            Section {
                ForEach(breakpointRows, id: \.self) { row in
                    Button { workspace.reveal(row.url, at: .init(line: row.line, character: 0)) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "circle.fill").font(.system(size: 7))
                                .foregroundStyle(debug.isUnverified(row.line, in: row.url) ? Color.secondary : Color.red)
                            Text(row.url.lastPathComponent).lineLimit(1)
                            Spacer()
                            Text("\(row.line + 1)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Remove Breakpoint") { debug.toggleBreakpoint(row.url, line: row.line) } }
                }
            } header: {
                HStack {
                    Text("Breakpoints")
                    Spacer()
                    Button("Remove All", systemImage: "trash") { debug.removeAllBreakpoints(); workspace.scheduleSessionSave() }
                        .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Remove all breakpoints")
                }
            }
        }
        if debug.state.isActive || !debug.console.isEmpty {
            Section {
                DebugConsoleView(debug: debug)
            } header: {
                HStack {
                    Text("Debug Console")
                    Spacer()
                    Button("Clear", systemImage: "trash") { debug.clearConsole() }
                        .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Clear the debug console")
                }
            }
        }
    }

    private struct BreakpointRow: Hashable { let url: URL; let line: Int }

    private var breakpointRows: [BreakpointRow] {
        debug.breakpoints.sorted { $0.key.path < $1.key.path }.flatMap { url, lines in
            lines.sorted().map { BreakpointRow(url: url, line: $0) }
        }
    }

    @ViewBuilder private var startRow: some View {
        switch debug.state {
        case .idle:
            Button { workspace.startOrContinueDebugging() } label: {
                Label(workspace.activeDocument.map { "Debug \($0.url.lastPathComponent)" } ?? "Start Debugging", systemImage: "ladybug.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!workspace.canDebugActiveFile)
            .ulnaHoverLift()
            .help("Start Debugging (\(ShortcutStore.display(.startDebugging)))")
            if !workspace.canDebugActiveFile {
                Text("Debugging works for \(DebugPlan.supportedNames). Click a line number to set a breakpoint.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if debug.breakpoints.isEmpty {
                Text("Click a line number to set a breakpoint, then start debugging.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .installing: ProgressLabel(text: "Installing the debugger…")
        case .building: ProgressLabel(text: "Building with debug info…")
        case .starting: ProgressLabel(text: "Starting \(debug.sessionName)…")
        case .running:
            Label("Running \(debug.sessionName)", systemImage: "play.circle.fill").foregroundStyle(.green)
        case .stopped(let reason):
            Label("Paused (\(reason))", systemImage: "pause.circle.fill").foregroundStyle(.orange)
        }
    }
}

private struct ProgressLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
    }
}

private struct FrameRow: View {
    let frame: DebugFrame
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: selected ? "arrowtriangle.right.fill" : "circle.fill")
                .font(.system(size: selected ? 8 : 4))
                .foregroundStyle(selected ? Color.green : Color.secondary)
                .frame(width: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(frame.name).lineLimit(1).font(.system(.body, design: .monospaced))
                if let url = frame.url {
                    Text("\(url.lastPathComponent):\(frame.line)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .opacity(frame.url == nil ? 0.6 : 1)
        .contentShape(Rectangle())
    }
}

/// A variable with lazily loaded children.
private struct VariableNode: View {
    let variable: DebugVariable
    let debug: DebugModel
    let depth: Int
    @State private var expanded = false

    var body: some View {
        if variable.reference > 0 && depth < 8 {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded || (depth == 0 && variable.id == debug.scopes.first?.id && debug.children[variable.reference] != nil) },
                set: { open in
                    expanded = open
                    if open { Task { await debug.loadChildren(variable) } }
                }
            )) {
                ForEach(debug.children[variable.reference] ?? []) { child in
                    VariableNode(variable: child, debug: debug, depth: depth + 1)
                }
            } label: { label }
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 4) {
            Text(variable.name).foregroundStyle(depth == 0 ? .primary : Color.purple)
            if !variable.value.isEmpty {
                Text("=").foregroundStyle(.secondary)
                Text(variable.value).lineLimit(1).truncationMode(.tail)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .help(variable.type.map { "\(variable.name): \($0)\n\(variable.value)" } ?? variable.value)
        .textSelection(.enabled)
    }
}

/// Program output, debugger messages and an expression field.
struct DebugConsoleView: View {
    let debug: DebugModel
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(debug.console) { line in
                            Text(line.kind == .input ? "› " + line.text : line.text)
                                .foregroundStyle(color(line.kind))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .textSelection(.enabled)
                }
                .frame(height: 180)
                .onChange(of: debug.console.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            TextField("Evaluate expression", text: $input)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
                .onSubmit {
                    debug.evaluate(input)
                    input = ""
                }
                .disabled(!debug.state.isStopped)
                .help(debug.state.isStopped ? "Evaluate in the selected stack frame" : "Pause at a breakpoint to evaluate expressions")
        }
    }

    private func color(_ kind: DebugConsoleLine.Kind) -> Color {
        switch kind {
        case .output: .primary
        case .error: .red
        case .input: .accentColor
        case .info: .secondary
        }
    }
}

/// Floating step controls over the editor while a session is active, in Liquid Glass.
struct DebugToolbar: View {
    let workspace: WorkspaceModel
    let debug: DebugModel

    var body: some View {
        HStack(spacing: 2) {
            if debug.state.isStopped {
                button("Continue", "play.fill", .startDebugging) { debug.continueRunning() }
            } else {
                button("Pause", "pause.fill", .pauseDebugging) { debug.pause() }
                    .disabled(debug.state != .running)
            }
            button("Step Over", "arrow.uturn.forward", .stepOver) { debug.stepOver() }.disabled(!debug.state.isStopped)
            button("Step Into", "arrow.down.to.line", .stepInto) { debug.stepInto() }.disabled(!debug.state.isStopped)
            button("Step Out", "arrow.up.to.line", .stepOut) { debug.stepOut() }.disabled(!debug.state.isStopped)
            Divider().frame(height: 16).padding(.horizontal, 2)
            button("Restart", "arrow.clockwise", .restartDebugging) { debug.restart() }
            button("Stop", "stop.fill", .stopDebugging) { debug.stop() }.foregroundStyle(.red)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debug controls")
    }

    private func button(_ title: String, _ symbol: String, _ action: ShortcutAction, perform: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: perform)
            .labelStyle(.iconOnly)
            .buttonStyle(.ulnaIcon(inset: 5))
            .help("\(title) (\(ShortcutStore.display(action)))")
    }
}
