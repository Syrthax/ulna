import SwiftUI
import UlnaCore

/// The Testing sidebar: every test the project's frameworks report, with run buttons and outcomes.
struct TestingSidebarView: View {
    let workspace: WorkspaceModel
    @Bindable var model: TestingModel
    @State private var collapsed: Set<String> = []
    @State private var showOutput = false

    var body: some View {
        List {
            Section { header }
            if model.discovered, model.suites.isEmpty {
                Text("No tests found. Ulna understands SwiftPM, pytest, Go, Cargo, Jest and Vitest.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.suites) { suite in
                Section {
                    if let error = suite.error {
                        Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    ForEach(suite.groups, id: \.name) { group in
                        groupRow(suite.framework, group.name, group.items)
                        if !collapsed.contains(suite.id + group.name) {
                            ForEach(group.items) { item in testRow(suite.framework, item) }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(suite.framework.rawValue) · \(suite.items.count)")
                        Spacer()
                        runButton("Run all \(suite.framework.rawValue) tests") { model.run(suite.framework) }
                    }
                }
            }
            if !model.output.isEmpty {
                Section {
                    DisclosureGroup("Output", isExpanded: $showOutput) {
                        ScrollView {
                            Text(model.output)
                                .font(.system(size: 10, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(height: 220)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onAppear {
            model.setRoot(workspace.rootURL)
            if !model.discovered { model.discover() }
        }
    }

    @ViewBuilder private var header: some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .discovering:
                ProgressView().controlSize(.small)
                Text("Finding tests…").foregroundStyle(.secondary)
            case .running(let name):
                ProgressView().controlSize(.small)
                Text("Running \(name)…").lineLimit(1).foregroundStyle(.secondary)
            case .idle:
                if model.passed + model.failed > 0 {
                    count(model.passed, symbol: "checkmark.circle.fill", colour: .green)
                    count(model.failed, symbol: "xmark.circle.fill", colour: model.failed > 0 ? .red : .secondary)
                } else {
                    Text(model.discovered ? "\(model.total) tests" : "Tests").foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.phase == .idle {
                Button("Refresh", systemImage: "arrow.clockwise") { model.discover() }
                    .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Find tests again")
                Button("Run All", systemImage: "play.fill") { model.runAll() }
                    .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Run every test")
                    .disabled(model.suites.isEmpty)
            } else {
                Button("Stop", systemImage: "stop.fill") { model.cancel() }
                    .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Stop waiting for this run")
            }
        }
        .font(.callout)
        .accessibilityIdentifier("testing.header")
    }

    private func count(_ value: Int, symbol: String, colour: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(colour)
            Text("\(value)").monospacedDigit().foregroundStyle(colour)
        }
    }

    private func groupRow(_ framework: TestFramework, _ name: String, _ items: [TestItem]) -> some View {
        let key = framework.rawValue + name
        let open = !collapsed.contains(key)
        return HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
            status(for: items)
            Text(name).lineLimit(1).truncationMode(.head)
            Spacer()
            runButton("Run \(name)") { model.run(framework, items: items) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if open { collapsed.insert(key) } else { collapsed.remove(key) } }
    }

    private func testRow(_ framework: TestFramework, _ item: TestItem) -> some View {
        HStack(spacing: 6) {
            status(for: [item])
            Text(item.label).lineLimit(1)
            Spacer()
            runButton("Run \(item.label)") { model.run(framework, items: [item]) }
        }
        .padding(.leading, 16)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { open(item) }
        .contextMenu {
            Button("Run Test") { model.run(framework, items: [item]) }
            if item.file != nil { Button("Go to Test") { open(item) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.label), \(model.outcomes[item.id]?.rawValue ?? "not run")")
    }

    private func open(_ item: TestItem) {
        guard let file = item.file, let root = workspace.rootURL else { return }
        workspace.reveal(root.appendingPathComponent(file), at: .init(line: max((item.line ?? 1) - 1, 0), character: 0))
    }

    @ViewBuilder private func status(for items: [TestItem]) -> some View {
        let ids = items.map(\.id)
        if ids.contains(where: model.running.contains) {
            ProgressView().controlSize(.mini).frame(width: 12)
        } else if ids.contains(where: { model.outcomes[$0] == .failed }) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red).font(.system(size: 11))
        } else if !ids.isEmpty, ids.allSatisfy({ model.outcomes[$0] == .passed || model.outcomes[$0] == .skipped }),
                  ids.contains(where: { model.outcomes[$0] == .passed }) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 11))
        } else if ids.allSatisfy({ model.outcomes[$0] == .skipped }), !ids.isEmpty {
            Image(systemName: "arrow.uturn.right.circle").foregroundStyle(.secondary).font(.system(size: 11))
        } else {
            Image(systemName: "circle").foregroundStyle(.tertiary).font(.system(size: 11))
        }
    }

    private func runButton(_ help: String, action: @escaping () -> Void) -> some View {
        Button("Run", systemImage: "play.fill", action: action)
            .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 2)).font(.system(size: 10))
            .help(help)
            .disabled(model.phase != .idle)
    }
}
