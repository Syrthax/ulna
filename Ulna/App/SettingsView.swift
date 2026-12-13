import AppKit
import SwiftUI

/// Settings window (⌘,). Every change applies immediately, including to files and terminals already open.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Editor", systemImage: "character.cursor.ibeam") { EditorSettings() }
            Tab("Terminal", systemImage: "terminal") { TerminalSettings() }
            Tab("Run", systemImage: "play.circle") { RunSettings() }
        }
        .scenePadding()
        .frame(width: 560)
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
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.title)
                            .accessibilityAddTraits(appearance == option.rawValue ? .isSelected : [])
                        }
                    }
                }
            } footer: {
                Text("Editor colours follow it: VS Code Light Modern or Dark Modern.")
            }
            UpdateSettings()
            DiagnosticsSettings()
        }
        .formStyle(.grouped)
        .frame(height: 470)
    }
}

private struct UpdateSettings: View {
    @Bindable private var updater = UpdaterModel.shared

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: $updater.automaticChecks)
                .disabled(!updater.canCheck)
            Toggle("Download and install updates automatically", isOn: $updater.automaticDownloads)
                .disabled(!updater.canCheck || !updater.automaticChecks)
            Text("Ulna looks at the newest GitHub release once a day. A newer, signed version is installed when you quit, so the next launch is up to date.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Check Now") { updater.checkForUpdates() }
                .disabled(!updater.canCheck)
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
                Button("Report a Problem…") { Self.reportProblem() }
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("macOS records crashes and hangs and hands them to Ulna. They stay on this Mac; nothing is sent unless you attach one to an issue.")
        }
        .onAppear { count = CrashReporter.shared.reports.count }
    }

    private static func reportProblem() {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        let body = "**Ulna** \(version)\n**macOS** \(ProcessInfo.processInfo.operatingSystemVersionString)\n\n**What happened**\n\n"
        var components = URLComponents(string: "https://github.com/Syrthax/ulna/issues/new")
        components?.queryItems = [URLQueryItem(name: "body", value: body)]
        if let url = components?.url { NSWorkspace.shared.open(url) }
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
    @AppStorage(Key.suggestOnType) private var suggestOnType = true
    @AppStorage(Key.lineNumbers) private var lineNumbers = true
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
                Toggle("Show line numbers", isOn: $lineNumbers)
                Toggle("Wrap long lines", isOn: $wordWrap)
                    .help("When off, long lines scroll sideways. Toggle with ⌥Z.")
            }
            Section("Language") {
                Toggle("Show documentation and problems on hover", isOn: $hoverInfo)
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
