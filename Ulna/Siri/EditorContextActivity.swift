import AppIntents
import Foundation
import SwiftUI
import UlnaCore

/// Connects the active editor and its current selection to `NSUserActivity` and App Intents view annotations
/// so Siri / Apple Intelligence can resolve deictic references like "this function" or "that error".
enum EditorContextActivity {
    static let activityType = "dev.ulna.Ulna.editing"

    struct Payload: Hashable, Sendable {
        var fileURL: URL
        var fileName: String
        var relativePath: String
        var languageID: String
        var selection: TextSpan
        var selectedTextPreview: String
        var diagnosticCount: Int

        var entityIdentifier: EntityIdentifier {
            EntityIdentifier(for: CodeFileEntity.self, identifier: fileURL.standardizedFileURL.path)
        }
    }

    @MainActor
    static func payload(for document: EditorDocument, in workspace: WorkspaceModel) -> Payload {
        let selection = document.selectionSpan
        let preview: String
        if document.hasEditor {
            let nsRange = document.editor.lineIndex.nsRange(of: selection)
            let raw = (document.editor.text as NSString).ulnaSubstring(with: nsRange)
            preview = String(raw.prefix(4000))
        } else {
            preview = ""
        }
        return Payload(
            fileURL: document.url.standardizedFileURL,
            fileName: document.name,
            relativePath: workspace.relativePath(document.url),
            languageID: document.language.rawValue,
            selection: selection,
            selectedTextPreview: preview,
            diagnosticCount: workspace.diagnostics(for: document).count
        )
    }

    static func populate(_ activity: NSUserActivity, with payload: Payload) {
        activity.title = "Editing \(payload.fileName)"
        activity.isEligibleForSearch = true
        activity.appEntityIdentifier = payload.entityIdentifier
        activity.webpageURL = nil
        activity.targetContentIdentifier = payload.fileURL.standardizedFileURL.path
        activity.addUserInfoEntries(from: [
            "filePath": payload.fileURL.path,
            "relativePath": payload.relativePath,
            "languageID": payload.languageID,
            "selectionStartLine": payload.selection.start.line,
            "selectionStartCharacter": payload.selection.start.character,
            "selectionEndLine": payload.selection.end.line,
            "selectionEndCharacter": payload.selection.end.character,
            "selectedText": payload.selectedTextPreview,
            "diagnosticCount": payload.diagnosticCount,
        ])
    }
}

/// Keeps App Intents view annotations and `IDEBridge` synchronized with the active document and text selection.
struct EditorContextAnnotationModifier: ViewModifier {
    let workspace: WorkspaceModel
    let document: EditorDocument?

    private var payload: EditorContextActivity.Payload? {
        guard let document else { return nil }
        return EditorContextActivity.payload(for: document, in: workspace)
    }

    func body(content: Content) -> some View {
        content
            .appEntityIdentifier(payload?.entityIdentifier)
            .userActivity(EditorContextActivity.activityType, element: payload) { item, activity in
                EditorContextActivity.populate(activity, with: item)
            }
            .onAppear {
                IDEBridge.shared.recordOnScreenContext(fileURL: document?.url, selection: document?.selectionSpan)
            }
            .onChange(of: document?.id) { _, _ in
                IDEBridge.shared.recordOnScreenContext(fileURL: document?.url, selection: document?.selectionSpan)
            }
            .onChange(of: document?.selectionSpan) { _, newSpan in
                IDEBridge.shared.recordOnScreenContext(fileURL: document?.url, selection: newSpan)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                IDEBridge.shared.recordOnScreenContext(fileURL: document?.url, selection: document?.selectionSpan)
            }
    }
}

extension View {
    func siriEditorContext(workspace: WorkspaceModel, document: EditorDocument?) -> some View {
        modifier(EditorContextAnnotationModifier(workspace: workspace, document: document))
    }
}
