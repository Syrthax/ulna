import Foundation
import UlnaCore

/// Tasks the project defines (npm scripts, make targets, cargo, SwiftPM, Go, `.vscode/tasks.json`), run in a terminal.
extension WorkspaceModel {
    func showTasks() {
        guard let root = rootURL else { return }
        let tasks = TaskScanner.tasks(in: root)
        guard !tasks.isEmpty else {
            notice = Notice(title: "No Tasks Found",
                            message: "Ulna looks for .vscode/tasks.json, package.json scripts, a Makefile, Cargo.toml, Package.swift and go.mod in the folder.")
            return
        }
        let items = tasks.enumerated().map { offset, task in
            PickerItem(id: offset, title: task.name, detail: "\(task.command) · \(task.source.rawValue)",
                       symbol: task.isBuild ? "hammer" : "play.rectangle",
                       action: { [weak self] in self?.run(task) })
        }
        picker = PalettePicker(prompt: "Run a task", items: items)
        palette = .picker
    }

    /// ⇧⌘B: the default build task, or a list when the project has none.
    func runBuildTask() {
        guard let root = rootURL else { return }
        if let task = TaskScanner.buildTask(in: TaskScanner.tasks(in: root)) { run(task) } else { showTasks() }
    }

    func run(_ task: ProjectTask) {
        guard let root = rootURL else { return }
        if documents.contains(where: \.isDirty) { saveAll() }
        terminals.newTerminal(in: root, title: task.name)
        terminals.run(task.command, in: root)
    }
}
