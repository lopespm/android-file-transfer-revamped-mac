import Foundation

/// Pure, testable listing logic: sort once, filter cheaply.
///
/// Sorting is done once when a listing arrives (see
/// `FileBrowserViewModel.reload()`), not on every body evaluation.
/// Filtering is a plain case-insensitive substring test — no
/// `localizedCaseInsensitiveContains` per row per render.
public enum FileListing {
    /// Folders first, then case-insensitive name order.
    public static func sorted(_ entries: [FileNode]) -> [FileNode] {
        entries.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Case-insensitive substring filter over an already-sorted list.
    public static func filtered(_ entries: [FileNode], searchText: String) -> [FileNode] {
        guard !searchText.isEmpty else { return entries }
        let needle = searchText.lowercased()
        return entries.filter { $0.name.lowercased().contains(needle) }
    }
}
