import AppKit
import SwiftUI
import UlnaCore

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Settings window (⌘,). Every change applies immediately, including to files and terminals already open.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Editor", systemImage: "character.cursor.ibeam") { EditorSettings() }
            Tab("Terminal", systemImage: "terminal") { TerminalSettings() }
            Tab("Run", systemImage: "play.circle") { RunSettings() }
            Tab("Keyboard", systemImage: "keyboard") { KeyboardSettingsView() }
            Tab("Intelligence", systemImage: "sparkles") { IntelligenceSettingsView() }
            Tab("Updates", systemImage: "arrow.triangle.2.circlepath") { UpdatesSettingsView() }
            Tab("GitHub", systemImage: "chevron.left.forwardslash.chevron.right") { GitHubSettingsView() }
        }
        .scenePadding()
        .frame(width: 650)
    }
}

private typealias Key = Preferences.Key

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage(Key.appearance) private var appearance = Preferences.Appearance.system.rawValue

    var body: some View {
        Form {
            Section {
                LabeledContent("Appearance") {
                    HStack(spacing: 14) {
                        ForEach(Preferences.Appearance.allCases) { option in
                            Button { appearance = option.rawValue } label: {
                                AppearanceSwatch(option: option, isSelected: appearance == option.rawValue)
                            }
                            .buttonStyle(.ulnaHover)
                            .accessibilityLabel(option.title)
                            .accessibilityAddTraits(appearance == option.rawValue ? .isSelected : [])
                        }
                    }
                }
            } footer: {
                Text("Editor colours follow it: VS Code Light Modern or Dark Modern. A colour theme below sets its own.")
            }
            ThemeSettings()
            SyncSettings()
            DiagnosticsSettings()
        }
        .formStyle(.grouped)
        .frame(height: 560)
    }
}

/// Colour and file icon themes from installed extensions (One Dark Pro, Material Icon Theme…).
private struct ThemeSettings: View {
    @AppStorage(Key.colorTheme) private var colorTheme = ""
    @AppStorage(Key.iconTheme) private var iconTheme = ""
    private var store: ThemeStore { ThemeStore.shared }

    var body: some View {
        Section {
            Picker("Colour theme", selection: $colorTheme) {
                Text("Ulna (follows Appearance)").tag("")
                ForEach(store.colorThemes) { theme in
                    Text(theme.label).tag(theme.id)
                }
                if !colorTheme.isEmpty, !store.colorThemes.contains(where: { $0.id == colorTheme }) {
                    Text("Missing (extension removed)").tag(colorTheme)
                }
            }
            Picker("File icons", selection: $iconTheme) {
                Text("Ulna").tag("")
                ForEach(store.iconThemes) { theme in
                    Text(theme.label).tag(theme.id)
                }
                if !iconTheme.isEmpty, !store.iconThemes.contains(where: { $0.id == iconTheme }) {
                    Text("Missing (extension removed)").tag(iconTheme)
                }
            }
        } header: {
            Text("Themes")
        } footer: {
            Text(store.colorThemes.isEmpty && store.iconThemes.isEmpty
                 ? "Install a theme from the Extensions sidebar (One Dark Pro, Dracula, Material Icon Theme…) to choose it here."
                 : "Themes come from installed extensions. Command palette: Preferences: Color Theme… / File Icon Theme….")
        }
    }
}

/// Settings, shortcuts, themes and the extension list shared between Macs through iCloud Drive.
private struct SyncSettings: View {
    @AppStorage(SettingsSyncService.enabledKey) private var enabled = false
    private var sync: SettingsSyncService { SettingsSyncService.shared }

    var body: some View {
        Section {
            Toggle("Sync settings with iCloud Drive", isOn: $enabled)
                .onChange(of: enabled) { _, _ in sync.refresh() }
            if enabled {
                LabeledContent("Status") { Text(statusText).foregroundStyle(.secondary) }
                if !sync.missingExtensions.isEmpty {
                    LabeledContent("From your other Mac") {
                        HStack {
                            Text(sync.missingExtensions.count == 1 ? "1 extension" : "\(sync.missingExtensions.count) extensions")
                                .foregroundStyle(.secondary)
                                .help(sync.missingExtensions.joined(separator: "\n"))
                            Button("Install") { sync.installMissing() }
                        }
                    }
                }
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("""
            Settings, keyboard shortcuts and themes follow you to every Mac signed in to the same iCloud account, \
            through Ulna/Settings.json in iCloud Drive. Extensions installed on one Mac are offered on the others.
            """)
        }
    }

    private var statusText: String {
        switch sync.status {
        case .off: "Off"
        case .noICloudDrive: "iCloud Drive is off on this Mac"
        case .synced(let date): "Up to date · \(date.formatted(.relative(presentation: .named)))"
        case .applied(let name, let date): "Updated from \(name) · \(date.formatted(.relative(presentation: .named)))"
        case .failed(let message): "Couldn't write: \(message)"
        }
    }
}

private struct DiagnosticsSettings: View {
    @State private var count = CrashReporter.shared.reports.count

    var body: some View {
        Section {
            LabeledContent("Saved reports", value: count == 0 ? "None" : "\(count)")
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.open(CrashReporter.shared.directory) }
                    .ulnaHoverLift()
                Button("Report a Problem…") { Self.reportProblem() }
                    .ulnaHoverLift()
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("macOS records crashes and hangs and hands them to Ulna. They stay on this Mac; nothing is sent unless you attach one to an issue.")
        }
        .onAppear { count = CrashReporter.shared.reports.count }
    }

    private static func reportProblem() {
        if let url = AppInfo.newIssueURL { NSWorkspace.shared.open(url) }
    }
}

private struct AppearanceSwatch: View {
    let option: Preferences.Appearance
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6)
                .fill(fill)
                .frame(width: 64, height: 42)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Capsule().fill(Color(red: 0.34, green: 0.61, blue: 0.84)).frame(width: 22, height: 3)
                        Capsule().fill(Color(red: 0.81, green: 0.57, blue: 0.47)).frame(width: 34, height: 3)
                        Capsule().fill(Color(red: 0.42, green: 0.6, blue: 0.33)).frame(width: 16, height: 3)
                    }
                    .padding(7)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : .secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1)
                }
            Text(option.title)
                .font(.caption)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(.rect)
    }

    private var fill: AnyShapeStyle {
        switch option {
        case .light: AnyShapeStyle(Color(white: 0.98))
        case .dark: AnyShapeStyle(Color(white: 0.12))
        case .system:
            AnyShapeStyle(LinearGradient(
                stops: [.init(color: Color(white: 0.98), location: 0.5), .init(color: Color(white: 0.12), location: 0.5)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
        }
    }
}

// MARK: - Editor

private struct EditorSettings: View {
    @AppStorage(Key.fontName) private var fontName = ""
    @AppStorage(Key.fontSize) private var fontSize = 13.0
    @AppStorage(Key.tabSize) private var tabSize = 4
    @AppStorage(Key.insertSpaces) private var insertSpaces = true
    @AppStorage(Key.autoClosePairs) private var autoClosePairs = true
    @AppStorage(Key.formatOnSave) private var formatOnSave = false
    @AppStorage(Key.wordWrap) private var wordWrap = true
    @AppStorage(Key.hoverInfo) private var hoverInfo = true
    @AppStorage(Key.clickToOpenCall) private var clickToOpenCall = true
    @AppStorage(Key.suggestOnType) private var suggestOnType = true
    @AppStorage(Key.autoInstallServers) private var autoInstallServers = true
    @AppStorage(Key.minimap) private var minimap = true
    @AppStorage(Key.lineNumbers) private var lineNumbers = true
    @AppStorage(Key.breadcrumbs) private var breadcrumbs = true
    @AppStorage(Key.inlineBlame) private var inlineBlame = true
    @AppStorage(Key.inlayHints) private var inlayHints = true
    @AppStorage(Key.stickyScroll) private var stickyScroll = true
    @AppStorage(Key.codeLens) private var codeLens = true
    @State private var families: [String] = []

    var body: some View {
        Form {
            Section("Font") {
                Picker("Family", selection: $fontName) {
                    Text("SF Mono (System)").tag("")
                    if !families.isEmpty { Divider() }
                    ForEach(families, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }
                LabeledContent("Size") {
                    HStack {
                        Slider(value: $fontSize, in: Preferences.fontSizes, step: 1)
                            .frame(maxWidth: 220)
                        Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                FontPreview(font: Preferences.editorFont(size: fontSize))
            }
            Section("Indentation") {
                Picker("Tab size", selection: $tabSize) {
                    ForEach([2, 3, 4, 8], id: \.self) { Text("\($0) spaces").tag($0) }
                }
                Toggle("Insert spaces when pressing Tab", isOn: $insertSpaces)
            }
            Section("Typing") {
                Toggle("Auto-close brackets and quotes", isOn: $autoClosePairs)
                Toggle("Show suggestions while typing", isOn: $suggestOnType)
                    .help("When off, press ⌃Space to show suggestions.")
                Toggle("Install language servers automatically", isOn: $autoInstallServers)
                    .help("Downloads the language server for a file's language the first time you open one (needs internet).")
                Toggle("Show line numbers", isOn: $lineNumbers)
                Toggle("Show breadcrumbs above the editor", isOn: $breadcrumbs)
                Toggle("Show who last changed the current line (git blame)", isOn: $inlineBlame)
                Toggle("Show inlay hints (parameter names, inferred types)", isOn: $inlayHints)
                Toggle("Sticky scroll: keep the enclosing class and function at the top", isOn: $stickyScroll)
                Toggle("Minimap: a small picture of the whole file at the right edge", isOn: $minimap)
                Toggle("Show code lenses from extensions (Run test, references)", isOn: $codeLens)
                Toggle("Wrap long lines", isOn: $wordWrap)
                    .help("When off, long lines scroll sideways. Toggle with ⌥Z.")
            }
            Section("Language") {
                Toggle("Show documentation and problems on hover", isOn: $hoverInfo)
                Toggle("Click a function call to open its definition", isOn: $clickToOpenCall)
                    .help(
                        "Opens in a tab when the function is in another file of your project. "
                            + "Package and library functions never open; hover them to see which package they come from."
                    )
                Toggle("Format files when saving", isOn: $formatOnSave)
                    .help("Uses the language server’s formatter, or a formatter extension. Never blocks saving.")
            }
        }
        .formStyle(.grouped)
        .frame(height: 640)
        .task { families = Preferences.monospacedFamilies() }
    }
}

/// A few lines of code in the chosen font and VS Code's colours.
private struct FontPreview: View {
    let font: NSFont
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let keyword = dark ? Color(hex: 0x569CD6) : Color(hex: 0x0000FF)
        let function = dark ? Color(hex: 0xDCDCAA) : Color(hex: 0x795E26)
        let string = dark ? Color(hex: 0xCE9178) : Color(hex: 0xA31515)
        let comment = dark ? Color(hex: 0x6A9955) : Color(hex: 0x008000)
        let plain = dark ? Color(hex: 0xCCCCCC) : Color(hex: 0x3B3B3B)
        VStack(alignment: .leading, spacing: 2) {
            Text("// Hello from Ulna").foregroundStyle(comment)
            Text("\(Text("func").foregroundStyle(keyword)) \(Text("greet").foregroundStyle(function))(name) {")
                .foregroundStyle(plain)
            Text("    print(\(Text(verbatim: "\"Hi, \\(name)!\"").foregroundStyle(string)))").foregroundStyle(plain)
            Text("}").foregroundStyle(plain)
        }
        .font(Font(font))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(dark ? Color(hex: 0x1F1F1F) : .white, in: .rect(cornerRadius: 8))
        .accessibilityLabel("Font preview")
    }
}

// MARK: - Terminal

private struct TerminalSettings: View {
    @AppStorage(Key.terminalFontSize) private var fontSize = 12.0
    @AppStorage(Key.optionAsMeta) private var optionAsMeta = false

    var body: some View {
        Form {
            Section("Text") {
                LabeledContent("Font size") {
                    HStack {
                        Slider(value: $fontSize, in: Preferences.fontSizes, step: 1)
                            .frame(maxWidth: 220)
                        Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }
            Section {
                Toggle("Use Option as Meta key", isOn: $optionAsMeta)
            } footer: {
                Text("On: Option+B / Option+F move by word in the shell. Off: Option types special characters (#, €, …).")
            }
        }
        .formStyle(.grouped)
        .frame(height: 260)
    }
}

// MARK: - Run

private struct RunSettings: View {
    @AppStorage(Key.clearBeforeRun) private var clearBeforeRun = false
    @AppStorage(Key.errorNotifications) private var errorNotifications = true
    @AppStorage(Key.notificationSeconds) private var seconds = 8.0

    var body: some View {
        Form {
            Section("Terminal") {
                Toggle("Clear the Run terminal before each run", isOn: $clearBeforeRun)
            }
            Section {
                Toggle("Show a notification when a run fails with an error", isOn: $errorNotifications)
                LabeledContent("Dismiss after") {
                    HStack {
                        Slider(value: $seconds, in: Preferences.notificationRange, step: 1)
                            .frame(maxWidth: 220)
                        Text("\(Int(seconds)) s").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!errorNotifications)
            } header: {
                Text("Error Notifications")
            } footer: {
                Text("Shows the file, line and message; click it to jump there. Hover to keep it open, swipe right to dismiss.")
            }
        }
        .formStyle(.grouped)
        .frame(height: 320)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - Intelligence

private struct IntelligenceSettingsView: View {
    @AppStorage(Key.aiProvider) private var providerRaw = CodingAgentProviderKind.appleFoundationModel.rawValue
    @State private var model = ""
    @State private var endpoint = ""
    @State private var apiKey = ""

    private var provider: CodingAgentProviderKind {
        CodingAgentProviderKind(rawValue: providerRaw) ?? .appleFoundationModel
    }

    var body: some View {
        Form {
            Section("Siri & Coding Agent Routing") {
                Picker("Provider", selection: $providerRaw) {
                    ForEach(CodingAgentProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind.rawValue)
                    }
                }
                if provider == .appleFoundationModel {
                    LabeledContent("On-Device Model") {
                        appleIntelligenceStatus
                    }
                } else {
                    TextField("Model", text: $model, prompt: Text(provider.defaultModel))
                    TextField("Endpoint", text: $endpoint, prompt: Text(provider.defaultEndpoint))
                    if provider.requiresAPIKey {
                        SecureField("API Key", text: $apiKey, prompt: Text("Required for \(provider.displayName)"))
                    }
                }
            }
            Section {
                Text("Ask Siri “Vibe code in Ulna”, “Fix errors in Ulna”, “Explain this code in Ulna”, or “Run workspace task in Ulna”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Shortcuts") {
                        let url = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
                        NSWorkspace.shared.open(url)
                    }
                    .ulnaHoverLift()
                }
            } header: {
                Text("Siri & Shortcuts")
            } footer: {
                if provider == .appleFoundationModel {
                    Text("Uses Apple's on-device Foundation Models when Apple Intelligence is enabled on this Mac.")
                } else {
                    Text("Requests include your active file context, selection, symbols, and diagnostics.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 340)
        .onAppear(perform: load)
        .onChange(of: providerRaw) { _, _ in load() }
        .onChange(of: model) { _, value in Preferences.store.set(value, forKey: Key.aiModelPrefix + providerRaw) }
        .onChange(of: endpoint) { _, value in Preferences.store.set(value, forKey: Key.aiEndpointPrefix + providerRaw) }
        .onChange(of: apiKey) { _, value in AIKeychain.write(value, account: providerRaw) }
    }

    /// Each provider keeps its own model, endpoint and key, so switching never sends one vendor's key or model name to another.
    private func load() {
        model = Preferences.aiModel(for: providerRaw)
        endpoint = Preferences.aiEndpoint(for: providerRaw)
        apiKey = Preferences.aiAPIKey(for: providerRaw)
    }

    @ViewBuilder
    private var appleIntelligenceStatus: some View {
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available:
            Label("Available", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled:
                Label("Turn on Apple Intelligence in System Settings", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            case .deviceNotEligible:
                Label("Mac not eligible (use an external provider)", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            case .modelNotReady:
                Label("Model downloading or preparing…", systemImage: "arrow.down.circle")
                    .foregroundStyle(.secondary)
            @unknown default:
                Label("Unavailable", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.secondary)
            }
        }
        #else
        Label("Unavailable in this SDK", systemImage: "xmark.circle")
            .foregroundStyle(.secondary)
        #endif
    }
}
