import SwiftUI
import UlnaLSP

/// Shows an extension's question: buttons, a list to pick from, or a text field.
struct HostPromptSheet: View {
    let prompt: HostPrompt
    let host: ExtensionHostModel
    @State private var text = ""
    @State private var picked: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch prompt.kind {
            case .message(let severity, let message, let buttons):
                Label(severity == "error" ? "Extension error" : severity == "warning" ? "Extension warning" : "Extension",
                      systemImage: severity == "info" ? "info.circle" : "exclamationmark.triangle")
                    .font(.headline)
                Text(message).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Dismiss", role: .cancel) { host.answer(.null) }.ulnaHoverLift()
                    ForEach(buttons, id: \.self) { title in
                        Button(title) { host.answer(.string(title)) }.ulnaHoverLift()
                    }
                }
            case .pick(let placeholder, let items, let many):
                Text(placeholder).font(.headline)
                List(items, id: \.self, selection: many ? $picked : Binding(get: { picked }, set: { picked = $0 })) { item in
                    Text(item).contentShape(Rectangle())
                        .onTapGesture(count: many ? 1 : 2) { if !many { host.answer(.string(item)) } }
                }
                .frame(minHeight: 160)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { host.answer(.null) }.ulnaHoverLift()
                    Button("OK") {
                        let chosen = items.filter { picked.contains($0) }
                        host.answer(many ? .array(chosen.map(JSONValue.string)) : (chosen.first.map(JSONValue.string) ?? .null))
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
                    .ulnaHoverLift()
                }
            case .input(let message, let value, let placeholder):
                if !message.isEmpty { Text(message).font(.headline) }
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .onAppear { text = value }
                    .onSubmit { host.answer(.string(text)) }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { host.answer(.null) }.ulnaHoverLift()
                    Button("OK") { host.answer(.string(text)) }.keyboardShortcut(.defaultAction).ulnaHoverLift()
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled()
    }
}
