import Foundation

public typealias ProgressHandler = @Sendable (UInt64, UInt64) -> Void

/// Transport abstraction. MTP is implemented now; ADB slots in later
/// behind this same protocol with no UI changes.
public protocol DeviceTransport: Sendable {
    func enumerateDevices() async throws -> [Device]
    func connect(_ device: Device) async throws -> Connection
    func disconnect(_ connection: any Connection) async
    func storages(_ connection: Connection) async throws -> [Storage]
    func list(_ connection: Connection, storage: Storage, parentID: UInt32) async throws -> [FileNode]
    func download(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws
    func downloadFolder(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws
    func upload(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool) async throws -> UploadResult
    func uploadFolder(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool) async throws -> UploadResult
    func makeFolder(_ connection: Connection, name: String, storage: Storage, parentID: UInt32) async throws
    func delete(_ connection: Connection, items: [FileNode]) async throws
    func rename(_ connection: Connection, item: FileNode, to newName: String) async throws
}

public extension DeviceTransport {
    /// Downloads a selection with one byte total, including every nested file.
    /// Listing first gives each file an explicit offset; callback values alone
    /// cannot reliably identify boundaries between equally sized files.
    func downloadWithOverallProgress(_ connection: any Connection, nodes: [FileNode],
                                     to directory: URL, progress: @escaping ProgressHandler) async throws {
        var entries: [DownloadEntry] = []
        var visited = Set<UInt32>()
        for node in nodes {
            entries += try await downloadEntries(connection, node: node, in: directory, visited: &visited)
        }
        let total = entries.reduce(UInt64(0)) { sum, entry in
            entry.node.isFolder ? sum : saturatedByteSum(sum, entry.node.size)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        progress(0, total)
        var completed: UInt64 = 0
        for entry in entries {
            try Task.checkCancellation()
            if entry.node.isFolder {
                try FileManager.default.createDirectory(at: entry.destination, withIntermediateDirectories: false)
            } else {
                let offset = completed
                let size = entry.node.size
                try await download(connection, node: entry.node, to: entry.destination) { sent, _ in
                    progress(min(total, saturatedByteSum(offset, min(sent, size))), total)
                }
                try Task.checkCancellation()
                let info = try FileManager.default.attributesOfItem(atPath: entry.destination.path)
                guard info[.type] as? FileAttributeType == .typeRegular,
                      info[.size] as? UInt64 == size else {
                    throw TransportError.general("Incomplete download of \(entry.node.name)")
                }
                completed = saturatedByteSum(completed, size)
                progress(completed, total)
            }
        }
        progress(total, total)
    }

    private func downloadEntries(_ connection: any Connection, node: FileNode,
                                 in directory: URL, visited: inout Set<UInt32>) async throws -> [DownloadEntry] {
        guard PathHelper.isValidName(node.name), node.itemID != 0, node.itemID != PathHelper.rootID,
              visited.insert(node.itemID).inserted else {
            throw TransportError.general("Invalid or repeated device entry")
        }
        try Task.checkCancellation()
        let destination = directory.appendingPathComponent(node.name, isDirectory: node.isFolder)
        var entries = [DownloadEntry(node: node, destination: destination)]
        if node.isFolder {
            let storage = Storage(rawID: node.storageID, label: "", totalBytes: 0, freeBytes: 0)
            let children = try await list(connection, storage: storage, parentID: node.itemID)
            for child in children {
                guard child.storageID == node.storageID, child.parentID == node.itemID else {
                    throw TransportError.general("Inconsistent device folder listing")
                }
                entries += try await downloadEntries(connection, node: child, in: destination, visited: &visited)
            }
        }
        return entries
    }

    func disconnect(_ connection: any Connection) async {}

    func upload(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler) async throws -> UploadResult {
        try await upload(connection, from: source, to: storage, parentID: parentID, progress: progress, overwrite: false)
    }

    func uploadFolder(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler) async throws -> UploadResult {
        try await uploadFolder(connection, from: source, to: storage, parentID: parentID, progress: progress, overwrite: false)
    }
}

public enum UploadResult: Sendable {
    case uploaded
    case nameExists
}

/// Opaque connection handle. Implementations own the underlying session.
public protocol Connection: Sendable, Hashable {}

/// Path helpers shared by transports and UI.
public enum PathHelper {
    public static let rootID: UInt32 = 0xFFFF_FFFF

    public static func childPath(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    public static func parentPath(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    public static func lastComponent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.utf8.contains(47) && !name.utf8.contains(0) && name != "." && name != ".."
    }

    /// Normalises a local file URL into a stable path URL.
    /// Finder drags may provide file-reference URLs that are not suitable for
    /// direct path-based C APIs.
    public static func localFileURL(from url: URL) -> URL {
        guard url.isFileURL else { return url }
        let resolved = (url as NSURL).filePathURL as URL? ?? url
        return resolved.standardizedFileURL
    }
}

private struct DownloadEntry {
    let node: FileNode
    let destination: URL
}

private func saturatedByteSum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    let sum = lhs.addingReportingOverflow(rhs)
    return sum.overflow ? UInt64.max : sum.partialValue
}
