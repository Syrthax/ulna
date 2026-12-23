import AppKit
import CoreSpotlight
import UniformTypeIdentifiers

/// Recent projects and files in Spotlight: type a project's name in Spotlight and it opens in Ulna.
/// Only names and paths go in the index (no file contents), and Clear Recent removes them all.
enum SpotlightIndex {
    private static let foldersDomain = "dev.ulna.Ulna.recent.folders"
    private static let filesDomain = "dev.ulna.Ulna.recent.files"
    private static let folderPrefix = "folder:"
    private static let filePrefix = "file:"

    static func add(folder url: URL) {
        let attributes = CSSearchableItemAttributeSet(contentType: .folder)
        attributes.title = url.lastPathComponent
        attributes.displayName = url.lastPathComponent
        attributes.contentDescription = "Project in Ulna · \(abbreviated(url))"
        attributes.keywords = ["Ulna", "project", "code", url.lastPathComponent]
        attributes.contentURL = url
        attributes.lastUsedDate = Date()
        index(CSSearchableItem(uniqueIdentifier: folderPrefix + url.path, domainIdentifier: foldersDomain, attributeSet: attributes))
    }

    static func add(file url: URL) {
        let type = UTType(filenameExtension: url.pathExtension) ?? .sourceCode
        let attributes = CSSearchableItemAttributeSet(contentType: type)
        attributes.title = url.lastPathComponent
        attributes.displayName = url.lastPathComponent
        attributes.contentDescription = "Open in Ulna · \(abbreviated(url.deletingLastPathComponent()))"
        attributes.keywords = ["Ulna", url.lastPathComponent]
        attributes.contentURL = url
        attributes.lastUsedDate = Date()
        index(CSSearchableItem(uniqueIdentifier: filePrefix + url.path, domainIdentifier: filesDomain, attributeSet: attributes))
    }

    static func clear() {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [foldersDomain, filesDomain]) { _ in }
    }

    /// What a Spotlight result asks for: a folder to open, or a file (opened inside its project when one is open).
    enum Target { case folder(URL), file(URL) }

    static func target(of activity: NSUserActivity) -> Target? {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        if identifier.hasPrefix(folderPrefix) { return .folder(URL(fileURLWithPath: String(identifier.dropFirst(folderPrefix.count)))) }
        if identifier.hasPrefix(filePrefix) { return .file(URL(fileURLWithPath: String(identifier.dropFirst(filePrefix.count)))) }
        return nil
    }

    private static func index(_ item: CSSearchableItem) {
        #if DEBUG
        // Scripted test launches open scratch folders: keep them out of the user's Spotlight.
        if UserDefaults.standard.string(forKey: "UlnaDebugSnapshot") != nil { return }
        #endif
        item.expirationDate = Date().addingTimeInterval(60 * 60 * 24 * 90)
        CSSearchableIndex.default().indexSearchableItems([item]) { _ in }
    }

    private static func abbreviated(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
