import Foundation

/// Pure planning for drag-out exports: where a downloaded node lands
/// in the temp directory, and which URLs are our own exports (so the
/// file-list drop destination can ignore them instead of uploading
/// them back to the device).
public enum DragExport {
    /// A fresh, unique temp directory per export. The caller creates it.
    public static func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("android-file-transfer-revamped-drag-\(UUID().uuidString)", isDirectory: true)
    }

    /// One destination for every exported node. Each destination is
    /// independent, so a multi-item drag is flattened into separate
    /// promised files instead of an intermediary directory.
    public static func exportDestinations(in tempDirectory: URL, for nodes: [FileNode]) -> [URL] {
        nodes.map { destination(in: tempDirectory, for: $0) }
    }

    /// Backwards-compatible single-node planner.
    public static func exportDestination(in tempDirectory: URL, for nodes: [FileNode]) -> URL? {
        nodes.count == 1 ? destination(in: tempDirectory, for: nodes[0]) : nil
    }

    /// Destination inside `tempDirectory`: a file named after the node,
    /// or the named folder that the transport creates for a folder node.
    public static func destination(in tempDirectory: URL, for node: FileNode) -> URL {
        tempDirectory.appendingPathComponent(node.name)
    }

    /// Finder may pass either the drop directory or the final promised
    /// destination path to NSFilePromiseProvider callbacks. When the URL
    /// already exists and is a directory, treat it as the drop directory;
    /// otherwise treat it as the complete promised destination.
    public static func promisedDestination(in dropDirectory: URL, for node: FileNode) -> URL {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: dropDirectory.path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            return dropDirectory.appendingPathComponent(node.name, isDirectory: node.isFolder)
        }
        return dropDirectory
    }

    /// True for URLs produced by a drag-out export (temp `android-file-transfer-revamped-drag-*`
    /// directories). The file-list drop destination must ignore these:
    /// they are the app's own exports, not Finder files to upload.
    public static func isExportURL(_ url: URL) -> Bool {
        url.isFileURL && url.pathComponents.contains { $0.hasPrefix("android-file-transfer-revamped-drag-") }
    }
}
