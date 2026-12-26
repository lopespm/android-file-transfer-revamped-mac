import Foundation

/// Computes a unique destination URL for a download into a directory.
///
/// First principles: a download must never silently overwrite an
/// existing file, and two downloads of the same name must not collide.
/// The first free name wins: `name`, then `name (2)`, `name (3)`, …
/// Folders are directories, so the suffix goes before the extension
/// for files and at the end for folders.
public enum DownloadDestination {
    public static func uniqueDestination(in directory: URL, for node: FileNode,
                                         fileExists: (URL) -> Bool) -> URL {
        uniqueDestination(in: directory, name: node.name, isFolder: node.isFolder, fileExists: fileExists)
    }

    public static func uniqueDestination(in directory: URL, name: String, isFolder: Bool,
                                         fileExists: (URL) -> Bool) -> URL {
        let base = directory.appendingPathComponent(name)
        guard fileExists(base) else { return base }
        var counter = 2
        while true {
            let candidate: URL
            if isFolder {
                candidate = directory.appendingPathComponent("\(name) (\(counter))")
            } else {
                let ext = URL(fileURLWithPath: name).pathExtension
                let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
                candidate = ext.isEmpty
                    ? directory.appendingPathComponent("\(stem) (\(counter))")
                    : directory.appendingPathComponent("\(stem) (\(counter)).\(ext)")
            }
            if !fileExists(candidate) { return candidate }
            counter += 1
        }
    }
}

/// Snapshot before prompting. A later arrival must never inherit a Replace decision.
public struct LocalItem: Equatable, Sendable {
    private let volume: UInt64
    private let inode: UInt64
    private let size: UInt64
    private let modified: Date
    private let type: FileAttributeType

    public init?(_ url: URL) {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              let volume = info[.systemNumber] as? UInt64,
              let inode = info[.systemFileNumber] as? UInt64,
              let size = info[.size] as? UInt64,
              let modified = info[.modificationDate] as? Date,
              let type = info[.type] as? FileAttributeType else { return nil }
        self.volume = volume
        self.inode = inode
        self.size = size
        self.modified = modified
        self.type = type
    }
}

public struct LocalDownload: Sendable {
    public let destination: URL
    private let original: LocalItem?

    public init(destination: URL, replacing original: LocalItem?) {
        self.destination = destination
        self.original = original
    }

    /// Keep staging on the target volume. Only complete trees become visible at
    /// the requested name. Exclusive renames never merge folders or follow links.
    public func write(name: String, _ body: @Sendable (URL) async throws -> Void) async throws {
        guard PathHelper.isValidName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".android-file-transfer-revamped-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let item = staging.appendingPathComponent(name)
        try await body(staging)
        try Task.checkCancellation()
        guard let original else {
            try moveExclusive(item, destination)
            return
        }
        guard LocalItem(destination) == original else { throw CocoaError(.fileWriteFileExists) }
        let backup = parent.appendingPathComponent("Android File Transfer Revamped Backup \(UUID())")
        try moveExclusive(destination, backup)
        do {
            try moveExclusive(item, destination)
        } catch {
            // If another writer claimed the name, leave both items intact.
            try? moveExclusive(backup, destination)
            throw error
        }
    }

    private func moveExclusive(_ from: URL, _ to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
