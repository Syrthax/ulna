import AppKit
import UlnaCore

/// An inline name field in the explorer.
enum TreeEdit: Equatable {
    /// `isFolder == nil` decides from the typed name: an extension, a dotfile or a known file name means a file.
    case create(parent: URL, isFolder: Bool?)
    case rename(URL)

    var parent: URL? {
        if case .create(let parent, _) = self { return parent.standardizedFileURL }
        return nil
    }

    /// Paths, not URLs: folder URLs differ by a trailing slash depending on where they came from.
    func isCreating(in folder: URL) -> Bool {
        guard case .create(let parent, _) = self else { return false }
        return parent.standardizedFileURL.path == folder.standardizedFileURL.path
    }

    func isRenaming(_ url: URL) -> Bool {
        guard case .rename(let target) = self else { return false }
        return target.standardizedFileURL.path == url.standardizedFileURL.path
    }
}

/// Explorer file operations: new file / folder, rename, move to Trash.
extension WorkspaceModel {
    /// The folder new entries go into: the selected folder, the selected file's folder, or the root.
    var creationTarget: URL? {
        guard let root = rootURL else { return nil }
        guard let selected = treeSelection, FileManager.default.fileExists(atPath: selected.path) else { return root }
        return Self.isDirectory(selected) ? selected : selected.deletingLastPathComponent()
    }

    /// Opens an inline "new file" / "new folder" field in `parent` (or next to the selection).
    func beginCreate(isFolder: Bool?, in parent: URL? = nil) {
        guard let target = parent ?? creationTarget else { return }
        treeEdit = .create(parent: target.standardizedFileURL, isFolder: isFolder)
    }

    func beginRename(_ url: URL) {
        guard let root = rootURL, url.standardizedFileURL.path != root.standardizedFileURL.path else { return }
        treeEdit = .rename(url.standardizedFileURL)
    }

    /// Validates a name while it's typed. nil means fine.
    func problem(with name: String, for edit: TreeEdit) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch edit {
        case .create(let parent, _):
            if trimmed.isEmpty { return nil } // empty just cancels
            if case .failure(let error) = FileOperations.validate(trimmed, in: parent) { return error.localizedDescription }
        case .rename(let url):
            if trimmed.isEmpty { return FileOperationError.emptyName.localizedDescription }
            if trimmed == url.lastPathComponent || trimmed.lowercased() == url.lastPathComponent.lowercased() { return nil }
            let result = FileOperations.validate(trimmed, in: url.deletingLastPathComponent(), allowNested: false)
            if case .failure(let error) = result { return error.localizedDescription }
        }
        return nil
    }

    /// Applies the inline edit. Returns false if the name was refused and the field should stay open.
    @discardableResult
    func commitTreeEdit(_ name: String) -> Bool {
        guard let edit = treeEdit else { return true }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch edit {
            case .create(let parent, let isFolder):
                guard !trimmed.isEmpty else { treeEdit = nil; return true }
                if isFolder ?? !FileOperations.looksLikeFile(trimmed) {
                    let folder = try FileOperations.createFolder(named: trimmed, in: parent)
                    language?.filesChanged([folder], type: 1)
                    treeEdit = nil
                    treeSelection = folder
                } else {
                    let file = try FileOperations.createFile(named: trimmed, in: parent)
                    language?.filesChanged([file], type: 1)
                    treeEdit = nil
                    open(file)
                    treeSelection = file
                }
            case .rename(let url):
                let renamed = try FileOperations.rename(url, to: trimmed)
                treeEdit = nil
                if renamed != url {
                    Haptics.confirm()
                    language?.filesChanged([url], type: 3)
                    language?.filesChanged([renamed], type: 1)
                    moveOpenDocuments(from: url, to: renamed)
                    if treeSelection.map({ FileOperations.isSameOrDescendant($0, of: url) }) ?? false {
                        treeSelection = FileOperations.rebase(treeSelection ?? renamed, from: url, to: renamed)
                    }
                }
            }
        } catch {
            notice = Notice(title: "Can’t Complete the Operation", message: error.localizedDescription)
            return false
        }
        refreshTree()
        return true
    }

    /// Drag and drop onto a folder (or the root): items from inside the workspace move, anything dragged in from
    /// elsewhere (Finder) is copied. Open tabs follow moved files. Returns whether anything changed.
    @discardableResult
    func drop(_ urls: [URL], into folder: URL) -> Bool {
        guard let root = rootURL, FileOperations.isSameOrDescendant(folder, of: root) else { return false }
        var changed = false
        for url in urls where url.isFileURL {
            let source = url.standardizedFileURL
            if source.path == root.standardizedFileURL.path { continue }
            let inside = FileOperations.isSameOrDescendant(source, of: root)
            do {
                guard let target = try FileOperations.transfer(source, into: folder, copy: !inside) else { continue }
                changed = true
                if inside { language?.filesChanged([source], type: 3) }
                language?.filesChanged([target], type: 1)
                if inside {
                    moveOpenDocuments(from: source, to: target)
                    if treeSelection.map({ FileOperations.isSameOrDescendant($0, of: source) }) ?? false {
                        treeSelection = FileOperations.rebase(treeSelection ?? target, from: source, to: target)
                    }
                }
            } catch {
                notice = Notice(title: "Can’t Move “\(source.lastPathComponent)”", message: error.localizedDescription)
            }
        }
        if changed { refreshTree() }
        return changed
    }

    func cancelTreeEdit() {
        treeEdit = nil
    }

    /// Asks before trashing. Only paths inside the workspace (never the root itself).
    func requestTrash(_ url: URL) {
        guard let root = rootURL, url.standardizedFileURL.path != root.standardizedFileURL.path,
              FileOperations.isSameOrDescendant(url, of: root) else { return }
        pendingTrash = url.standardizedFileURL
    }

    /// Unsaved files inside `url`, for the confirmation message.
    func dirtyDocuments(under url: URL) -> [EditorDocument] {
        documents.filter { $0.isDirty && FileOperations.isSameOrDescendant($0.url, of: url) }
    }

    func trash(_ url: URL) {
        pendingTrash = nil
        do {
            try FileOperations.trash(url)
        } catch {
            notice = Notice(title: "Can’t Move to Trash", message: error.localizedDescription)
            refreshTree()
            return
        }
        language?.filesChanged([url], type: 3)
        for document in documents where FileOperations.isSameOrDescendant(document.url, of: url) {
            close(document)
        }
        if treeSelection.map({ FileOperations.isSameOrDescendant($0, of: url) }) ?? false { treeSelection = nil }
        refreshTree()
    }

    /// Re-points open tabs after a rename, so unsaved edits follow the file. Language servers see close + open.
    private func moveOpenDocuments(from oldURL: URL, to newURL: URL) {
        for document in documents where FileOperations.isSameOrDescendant(document.url, of: oldURL) {
            language?.didClose(document)
            extensionHost.didClose(document)
            document.relocate(to: FileOperations.rebase(document.url, from: oldURL, to: newURL))
            language?.didOpen(document)
            extensionHost.didOpen(document)
        }
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// Terminal actions that need the editor.
extension WorkspaceModel {
    /// Sends the editor selection (or the current line) to the terminal and runs it.
    func runSelectedText() {
        guard let textView = activeDocument?.editor.textView else { return }
        let text = textView.string as NSString
        var range = text.ulnaClamp(textView.selectedRange())
        if range.length == 0 { range = text.lineRange(for: range) }
        let command = text.substring(with: range).trimmingCharacters(in: .newlines)
        guard !command.isEmpty else { return }
        terminals.run(command, in: rootURL)
    }

    /// Whether the Run button can do something with the active file.
    var canRunActiveFile: Bool {
        activeDocument.map { RunModel.plan(for: $0) != nil } ?? false
    }

    /// The Run button: saves, picks the compiler or interpreter for the file type, checks it's installed, and runs
    /// it in the "Run" terminal. A missing or outdated toolchain opens a sheet with the install/update command.
    func runActiveFile() {
        guard let document = activeDocument else { return }
        if document.isDirty, !save(document) { return }
        guard let plan = RunModel.plan(for: document) else {
            notice = Notice(
                title: "Can’t Run “\(document.name)”",
                message: "Ulna doesn’t know how to run \(document.language.displayName) files yet."
            )
            return
        }
        runner.onFailure = { [weak self] failure in self?.showRunFailure(failure) }
        runner.run(plan, file: document.url, terminals: terminals, directory: rootURL ?? document.url.deletingLastPathComponent())
    }

    /// A toast for a failed run: where the error is (click to go there), or at least how it ended.
    func showRunFailure(_ failure: RunFailure) {
        guard Preferences.errorNotifications else { return }
        if let location = failure.location {
            var message = location.message
            if message.hasPrefix("error: ") { message.removeFirst("error: ".count) }
            let column = location.column.map { ":\($0)" } ?? ""
            toasts.show(Toast(
                title: "\(location.file.lastPathComponent):\(location.line)\(column) — Error",
                message: message.isEmpty ? "Exited with code \(failure.status)" : message,
                location: location
            ))
        } else {
            let how = failure.signalDescription.map { "crashed (\($0))" } ?? "exited with code \(failure.status)"
            toasts.show(Toast(
                title: "\(failure.file.lastPathComponent) \(how)",
                message: failure.lastLine ?? "See the Run terminal for details.",
                symbol: "exclamationmark.triangle.fill", tint: .orange
            ))
        }
    }
}
