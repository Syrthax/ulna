import Observation
import UlnaLSP

/// What the suggestion popup shows.
@MainActor
@Observable
final class CompletionModel {
    var items: [CompletionRanking.Ranked] = []
    var selectedIndex = 0
    /// Items enriched by `completionItem/resolve`, by item id.
    var resolved: [Int: CompletionItem] = [:]
    var showDetails = true
    /// Bumped whenever the list is replaced. Item ids restart at 0 with every server response, so rows
    /// are keyed on this too, or SwiftUI keeps drawing rows from an earlier list.
    var revision = 0

    @ObservationIgnored var onAccept: ((Int) -> Void)?

    var selected: CompletionRanking.Ranked? {
        items.indices.contains(selectedIndex) ? items[selectedIndex] : nil
    }

    /// Best-known version of the selected item (resolved if available).
    var selectedDetail: CompletionItem? {
        guard let selected else { return nil }
        return resolved[selected.item.id] ?? selected.item
    }

    func move(by step: Int) {
        guard !items.isEmpty else { return }
        // Wraps like VS Code.
        selectedIndex = (selectedIndex + step % items.count + items.count) % items.count
    }

    func moveClamped(by step: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = max(0, min(items.count - 1, selectedIndex + step))
    }
}
