import Foundation

/// In-memory transport for UI tests and the `--demo` launch flag.
public actor FakeTransport: DeviceTransport {
    struct FakeConnection: Connection {
        let device: Device
        static func == (lhs: FakeConnection, rhs: FakeConnection) -> Bool { lhs.device.id == rhs.device.id }
        func hash(into hasher: inout Hasher) { hasher.combine(device.id) }
    }

    private var nodes: [UInt32: FileNode] = [:]
    private var children: [UInt32: [UInt32]] = [:] // parentID -> child IDs
    private var contents: [UInt32: Data] = [:]
    private var nextID: UInt32 = 100
    private let device = Device(busLocation: 1, devnum: 2, vendor: "Google", product: "Pixel 4a")
    private let storage = Storage(rawID: 1, label: "Internal storage", totalBytes: 110 * 1_073_741_824, freeBytes: 47 * 1_073_741_824)

    public init() {
        let seed = Self.seed()
        nodes = seed.nodes
        children = seed.children
        nextID = seed.nextID
    }

    private static func seed() -> (nodes: [UInt32: FileNode], children: [UInt32: [UInt32]], nextID: UInt32) {
        var nodes: [UInt32: FileNode] = [:]
        var children: [UInt32: [UInt32]] = [PathHelper.rootID: []]
        var nextID: UInt32 = 100
        func add(_ name: String, folder: Bool, size: UInt64 = 0, parent: UInt32 = PathHelper.rootID) -> FileNode {
            let id = nextID; nextID += 1
            let node = FileNode(itemID: id, parentID: parent, storageID: 1, name: name,
                                isFolder: folder, size: size,
                                modifiedDate: Date(timeIntervalSince1970: 1_768_000_000), filetype: folder ? 0 : 1)
            nodes[id] = node
            children[parent, default: []].append(id)
            children[id] = []
            return node
        }
        let dcim = add("DCIM", folder: true)
        add("Camera", folder: true, parent: dcim.itemID)
        add("IMG_2041.jpg", folder: false, size: 4_400_000, parent: dcim.itemID)
        add("VID_2040.mp4", folder: false, size: 182_000_000, parent: dcim.itemID)
        add("notes.txt", folder: false, size: 1_100)
        add("Music", folder: true)
        add("Documents", folder: true)
        return (nodes, children, nextID)
    }

    public func enumerateDevices() async throws -> [Device] { [device] }

    public func connect(_ device: Device) async throws -> Connection { FakeConnection(device: device) }

    public func storages(_ connection: Connection) async throws -> [Storage] { [storage] }

    public func list(_ connection: Connection, storage: Storage, parentID: UInt32) async throws -> [FileNode] {
        (children[parentID] ?? []).compactMap { nodes[$0] }
    }

    public func download(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {
        try await Task.sleep(for: .milliseconds(50))
        progress(node.size, node.size)
        guard nodes[node.itemID] == node else { throw CocoaError(.fileNoSuchFile) }
        let bytes = contents[node.itemID] ?? Data(count: Int(node.size))
        try bytes.write(to: destination, options: .withoutOverwriting)
    }

    public func upload(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool = false) async throws -> UploadResult {
        try Task.checkCancellation()
        let name = source.lastPathComponent
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        if !overwrite && children[parentID]?.contains(where: { nodes[$0]?.name == name }) == true { return .nameExists }
        let id = nextID; nextID += 1
        let bytes = try Data(contentsOf: source)
        let size = UInt64(bytes.count)
        contents[id] = bytes
        if let old = children[parentID]?.first(where: { nodes[$0]?.name == name }) {
            try await retainBackup(old, connection: connection)
        }
        nodes[id] = FileNode(itemID: id, parentID: parentID, storageID: storage.rawID, name: name,
                            isFolder: false, size: size, modifiedDate: Date(), filetype: 1)
        children[parentID, default: []].append(id)
        progress(size, size)
        return .uploaded
    }

    public func uploadFolder(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool = false) async throws -> UploadResult {
        try Task.checkCancellation()
        let name = source.lastPathComponent
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let existing = children[parentID]?.first(where: { nodes[$0]?.name == name })
        if existing != nil && !overwrite { return .nameExists }
        let contents = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let folderID = nextID; nextID += 1
        nodes[folderID] = FileNode(itemID: folderID, parentID: parentID, storageID: storage.rawID, name: name,
                                   isFolder: true, size: 0, modifiedDate: Date(), filetype: 0)
        var committed = false
        defer { if !committed { removeSubtree(folderID) } }
        children[folderID] = []
        for child in contents {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                _ = try await uploadFolder(connection, from: child, to: storage, parentID: folderID, progress: progress, overwrite: overwrite)
            } else {
                _ = try await upload(connection, from: child, to: storage, parentID: folderID, progress: progress, overwrite: overwrite)
            }
        }
        if let existing {
            try await retainBackup(existing, connection: connection)
        }
        children[parentID, default: []].append(folderID)
        committed = true
        return .uploaded
    }

    public func downloadFolder(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {
        try await downloadWithOverallProgress(connection, nodes: [node], to: destination, progress: progress)
    }

    private func retainBackup(_ id: UInt32, connection: any Connection) async throws {
        guard let old = nodes[id] else { throw CocoaError(.fileNoSuchFile) }
        try await rename(connection, item: old, to: "Android File Transfer Revamped Backup \(UUID())")
    }

    private func removeSubtree(_ id: UInt32) {
        for childID in children[id] ?? [] { removeSubtree(childID) }
        contents.removeValue(forKey: id)
        nodes.removeValue(forKey: id)
        children.removeValue(forKey: id)
    }

    public func makeFolder(_ connection: Connection, name: String, storage: Storage, parentID: UInt32) async throws {
        let id = nextID; nextID += 1
        nodes[id] = FileNode(itemID: id, parentID: parentID, storageID: storage.rawID, name: name,
                             isFolder: true, size: 0, modifiedDate: Date(), filetype: 0)
        children[parentID, default: []].append(id)
        children[id] = []
    }

    public func delete(_ connection: Connection, items: [FileNode]) async throws {
        for item in items {
            removeSubtree(item.itemID)
            children[item.parentID]?.removeAll { $0 == item.itemID }
        }
    }

    public func rename(_ connection: Connection, item: FileNode, to newName: String) async throws {
        guard PathHelper.isValidName(newName),
              !children[item.parentID, default: []].contains(where: { $0 != item.itemID && nodes[$0]?.name == newName }) else {
            throw TransportError.nameExists
        }
        guard var node = nodes[item.itemID] else { throw TransportError.general("Not found") }
        node = FileNode(itemID: node.itemID, parentID: node.parentID, storageID: node.storageID,
                        name: newName, isFolder: node.isFolder, size: node.size,
                        modifiedDate: node.modifiedDate, filetype: node.filetype)
        nodes[item.itemID] = node
    }
}
