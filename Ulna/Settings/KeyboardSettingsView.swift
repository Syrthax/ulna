import AppKit
import SwiftUI
import UlnaCore

/// The "Keyboard" tab: every shortcut grouped by menu, searchable, re-recordable. Assignments that duplicate another
/// command or belong to macOS are refused with the reason shown under the row.
struct KeyboardSettingsView: View {
    @AppStorage(ShortcutStore.defaultsKey) private var json = ""
    @State private var query = ""
    @State private var recording: ShortcutAction?
    @State private var problem: (action: ShortcutAction, text: String)?
    @State private var recorder = KeyRecorder()
    @FocusState private var searchFocused: Bool

    private var map: ShortcutMap { ShortcutMap(json: json) }

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                    ForEach(groups, id: \.group) { entry in
                        SettingsCard(title: entry.group.rawValue) {
                            VStack(spacing: 0) {
                                ForEach(entry.actions) { action in
                                    row(action)
                                    if action != entry.actions.last { Divider().opacity(0.5) }
                                }
                            }
                        }
                    }
                    if groups.isEmpty {
                        ContentUnavailableView.search(text: query).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            Text("Click a shortcut, then press the new keys. ⎋ cancels, ⌫ removes. Shortcuts need ⌘, ⌃ or ⌥ (function keys work alone), and can’t repeat or take over a macOS shortcut.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 580)
        .onDisappear { stopRecording() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search commands or keys", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .accessibilityIdentifier("keyboard.search")
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            Button("Restore Defaults") {
                stopRecording()
                var map = map
                map.resetAll()
                ShortcutStore.save(map)
                problem = nil
            }
            .disabled(map.overrides.isEmpty)
            .ulnaHoverLift()
        }
    }

    private var groups: [(group: ShortcutAction.Group, actions: [ShortcutAction])] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return ShortcutAction.Group.allCases.compactMap { group in
            let actions = ShortcutAction.allCases.filter { action in
                guard action.group == group else { return false }
                guard !needle.isEmpty else { return true }
                let keys = map.shortcut(for: action)?.display.lowercased() ?? ""
                return action.title.lowercased().contains(needle) || keys.contains(needle)
            }
            return actions.isEmpty ? nil : (group, actions)
        }
    }

    // MARK: - Rows

    private func row(_ action: ShortcutAction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(action.title)
                Spacer(minLength: 8)
                if map.isCustomized(action) {
                    Button("Reset to Default", systemImage: "arrow.counterclockwise") { reset(action) }
                        .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 4))
                        .help("Reset to \(action.defaultShortcut?.display ?? "no shortcut")")
                }
                chip(action)
            }
            if let problem, problem.action == action {
                Label(problem.text, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    private func chip(_ action: ShortcutAction) -> some View {
        let isRecording = recording == action
        let shortcut = map.shortcut(for: action)
        return Button {
            isRecording ? stopRecording() : startRecording(action)
        } label: {
            Text(isRecording ? "Type shortcut…" : (shortcut?.display ?? "Not set"))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isRecording ? Color.accentColor : (shortcut == nil ? .secondary : .primary))
                .frame(minWidth: 92)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .help("Change the shortcut for \(action.title)")
        .accessibilityLabel("\(action.title) shortcut")
        .accessibilityValue(shortcut?.display ?? "Not set")
    }

    // MARK: - Recording

    private func startRecording(_ action: ShortcutAction) {
        stopRecording()
        problem = nil
        recording = action
        recorder.start { event in handle(event, for: action) }
    }

    private func stopRecording() {
        recorder.stop()
        recording = nil
    }

    /// Returns nil to swallow the key (so it never reaches a menu item while recording).
    private func handle(_ event: NSEvent, for action: ShortcutAction) -> NSEvent? {
        let bare = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        if bare, event.keyCode == 53 { stopRecording(); return nil }                    // Esc
        if bare, event.keyCode == 51 || event.keyCode == 117 {                          // ⌫ / ⌦
            var map = map
            map.set(nil, for: action)
            ShortcutStore.save(map)
            stopRecording()
            return nil
        }
        guard let shortcut = KeyShortcut(event: event) else { NSSound.beep(); return nil }
        var map = map
        if let refused = map.set(shortcut, for: action) {
            problem = (action, refused.message)
            NSSound.beep()
            return nil
        }
        ShortcutStore.save(map)
        problem = nil
        stopRecording()
        return nil
    }

    private func reset(_ action: ShortcutAction) {
        var updated = map
        // The default may now belong to another command the user remapped; don't steal it silently.
        if let defaultKeys = action.defaultShortcut, let owner = updated.action(using: defaultKeys, excluding: action) {
            problem = (action, ShortcutProblem.taken(by: owner).message)
            return
        }
        updated.reset(action)
        ShortcutStore.save(updated)
        problem = nil
    }
}

/// Owns the local key-down monitor used while a shortcut is being recorded.
final class KeyRecorder {
    private var monitor: Any?

    func start(_ handler: @escaping (NSEvent) -> NSEvent?) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    deinit { stop() }
}
