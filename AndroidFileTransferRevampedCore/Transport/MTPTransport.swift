import Foundation
import CLibMTP

/// Decode a fixed-size C char array (imported as a tuple) as a UTF-8 string.
private func cString<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { raw in
        let end = raw.firstIndex(of: 0) ?? raw.count
        return String(decoding: raw[..<end], as: UTF8.self)
    }
}

/// Shared explicitly with the synchronous C callback. Cancellation must not
/// depend on Swift task context being present on libmtp's callback thread.
final class MTPTransferProgress: @unchecked Sendable {
    private let handler: ProgressHandler
    private let lock = NSLock()
    private var cancelled = false

    init(_ handler: @escaping ProgressHandler) { self.handler = handler }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }

    func report(_ sent: UInt64, _ total: UInt64) -> Int32 {
        if isCancelled { return 1 }
        if total > 0 { handler(sent, total) }
        return isCancelled ? 1 : 0
    }
}

/// The cancellation handler runs independently of the actor blocked in libmtp.
func withMTPTransferProgress<T: Sendable>(
    _ progress: @escaping ProgressHandler,
    operation: @Sendable (MTPTransferProgress) async throws -> T
) async throws -> T {
    let box = MTPTransferProgress(progress)
    return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        let result = try await operation(box)
        try box.checkCancellation()
        return result
    } onCancel: {
        box.cancel()
    }
}

let mtpProgressCallback: mtp_progress_cb = { sent, total, userData in
    guard let userData else { return 0 }
    return Unmanaged<MTPTransferProgress>.fromOpaque(userData).takeUnretainedValue().report(sent, total)
}

/// Sendable wrapper around a raw libmtp session pointer. The serialiser
/// actor is the only place that dereferences it.
private struct SessionHandle: @unchecked Sendable {
    let connection: MTPConnection
    let pointer: OpaquePointer
}

/// Serialises all libmtp access through one actor: libmtp is not
/// thread-safe and a device supports a single session.
private actor MTPSerialiser {
    private var sessions: [String: SessionHandle] = [:]

    func enumerate() throws -> [Device] {
        var raw: UnsafeMutablePointer<mtp_raw_device_t>?
        var count: Int = 0
        let rc = mtp_enumerate(&raw, &count)
        guard rc == MTP_OK, let raw else {
            throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
        }
        defer { mtp_free_devices(raw) }
        return (0..<count).map { i in
            let d = raw[i]
            return Device(busLocation: d.bus_location, devnum: d.devnum,
                          vendor: cString(d.vendor), product: cString(d.product))
        }
    }

    func open(_ device: Device) throws -> MTPConnection {
        if let old = sessions.removeValue(forKey: device.id) { mtp_close(old.pointer) }
        guard let session = mtp_open(device.busLocation, device.devnum) else {
            throw TransportError.fromBridge(MTP_ERR_OPEN_FAILED, rawError: String(cString: mtp_last_error()))
        }
        let connection = MTPConnection(device: device)
        sessions[device.id] = SessionHandle(connection: connection, pointer: session)
        return connection
    }

    func close(_ connection: MTPConnection) {
        let id = connection.device.id
        guard sessions[id]?.connection == connection else { return }
        if let handle = sessions.removeValue(forKey: id) { mtp_close(handle.pointer) }
    }

    func withSession<T>(_ connection: MTPConnection, _ body: (OpaquePointer) throws -> T) throws -> T {
        guard let handle = sessions[connection.device.id], handle.connection == connection else {
            throw TransportError.noDevice
        }
        return try body(handle.pointer)
    }

    func storages(_ device: MTPConnection) throws -> [Storage] {
        try withSession(device) { ptr in
            var raw: UnsafeMutablePointer<mtp_storage_t>?
            var count: Int = 0
            let rc = mtp_list_storages(ptr, &raw, &count)
            guard rc == MTP_OK, let raw else {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
            defer { mtp_free_storages(raw) }
            return (0..<count).map { i in
                let s = raw[i]
                let label = cString(s.description)
                return Storage(rawID: s.id, label: label.isEmpty ? "Storage \(s.id)" : label,
                               totalBytes: s.max_capacity, freeBytes: s.free_space)
            }
        }
    }

    func list(_ device: MTPConnection, storageID: UInt32, parentID: UInt32) throws -> [FileNode] {
        try withSession(device) { ptr in
            var raw: UnsafeMutablePointer<mtp_entry_t>?
            var count: Int = 0
            let rc = mtp_list(ptr, storageID, parentID, &raw, &count)
            guard rc == MTP_OK else {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
            guard let raw else { return [] }
            defer { mtp_free_entries(raw) }
            var seen = Set<UInt32>()
            return try (0..<count).map { i in
                let e = raw[i]
                guard seen.insert(e.item_id).inserted, !cString(e.name).contains("\u{fffd}") else {
                    throw TransportError.general("Ambiguous item in device listing")
                }
                return FileNode(itemID: e.item_id, parentID: e.parent_id, storageID: e.storage_id,
                                name: cString(e.name), isFolder: e.is_folder != 0,
                                size: e.size,
                                modifiedDate: e.modified_unix > 0 ? Date(timeIntervalSince1970: TimeInterval(e.modified_unix)) : nil,
                                filetype: Int(e.filetype))
            }
        }
    }

    func download(_ device: MTPConnection, itemID: UInt32, to destination: URL, box: MTPTransferProgress) throws {
        try box.checkCancellation()
        return try withSession(device) { ptr in
            let opaque = Unmanaged.passRetained(box).toOpaque()
            let rc = mtp_download(ptr, itemID, destination.path, mtpProgressCallback, opaque)
            Unmanaged<MTPTransferProgress>.fromOpaque(opaque).release()
            try box.checkCancellation()
            if rc != MTP_OK {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
        }
    }

    func upload(_ device: MTPConnection, from source: URL, storageID: UInt32, parentID: UInt32,
                box: MTPTransferProgress, overwrite: Bool) throws -> UploadResult {
        try box.checkCancellation()
        return try withSession(device) { ptr in
            var nameExists: Int32 = 0
            let opaque = Unmanaged.passRetained(box).toOpaque()
            let rc = mtp_upload(ptr, source.path, storageID, parentID, mtpProgressCallback, opaque, &nameExists, overwrite ? 1 : 0)
            Unmanaged<MTPTransferProgress>.fromOpaque(opaque).release()
            try box.checkCancellation()
            if rc != MTP_OK {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
            return nameExists != 0 ? .nameExists : .uploaded
        }
    }

    func uploadFolder(_ device: MTPConnection, from source: URL, storageID: UInt32, parentID: UInt32,
                      box: MTPTransferProgress, overwrite: Bool) throws -> UploadResult {
        try box.checkCancellation()
        return try withSession(device) { ptr in
            var nameExists: Int32 = 0
            let opaque = Unmanaged.passRetained(box).toOpaque()
            let rc = mtp_upload_folder(ptr, source.path, storageID, parentID, mtpProgressCallback, opaque, &nameExists, overwrite ? 1 : 0)
            Unmanaged<MTPTransferProgress>.fromOpaque(opaque).release()
            try box.checkCancellation()
            if rc != MTP_OK {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
            return nameExists != 0 ? .nameExists : .uploaded
        }
    }

    func makeFolder(_ device: MTPConnection, name: String, storageID: UInt32, parentID: UInt32) throws {
        try withSession(device) { ptr in
            guard PathHelper.isValidName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
            let rc = mtp_create_folder(ptr, name, storageID, parentID)
            if rc != MTP_OK {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
        }
    }

    private func validate(_ items: [FileNode], on device: MTPConnection) throws {
        for group in Dictionary(grouping: items, by: { $0.parentID }).values {
            guard let first = group.first else { continue }
            let listing = try list(device, storageID: first.storageID, parentID: first.parentID)
            guard Set(group).isSubset(of: Set(listing)) else {
                throw TransportError.general("Device items changed. Refresh and try again.")
            }
        }
    }

    func delete(_ device: MTPConnection, items: [FileNode]) throws {
        try validate(items, on: device)
        try withSession(device) { ptr in
            for item in items {
                try Task.checkCancellation()
                let rc = mtp_delete(ptr, item.itemID)
                if rc != MTP_OK {
                    throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
                }
            }
        }
    }

    func rename(_ device: MTPConnection, item: FileNode, to newName: String) throws {
        guard PathHelper.isValidName(newName) else { throw CocoaError(.fileWriteInvalidFileName) }
        try validate([item], on: device)
        try withSession(device) { ptr in
            let rc = mtp_rename(ptr, item.itemID, newName)
            if rc != MTP_OK {
                throw TransportError.fromBridge(rc, rawError: String(cString: mtp_last_error()))
            }
        }
    }
}

public struct MTPConnection: Connection {
    public let device: Device
    private let sessionID = UUID()
    fileprivate init(device: Device) { self.device = device }
}

public struct MTPTransport: DeviceTransport {
    private static let shared = MTPSerialiser()
    private let serialiser = Self.shared

    public init() {}

    public func enumerateDevices() async throws -> [Device] {
        try await serialiser.enumerate()
    }

    public func connect(_ device: Device) async throws -> Connection {
        try await serialiser.open(device)
    }

    public func disconnect(_ connection: any Connection) async {
        guard let connection = connection as? MTPConnection else { return }
        await serialiser.close(connection)
    }

    public func storages(_ connection: Connection) async throws -> [Storage] {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        return try await serialiser.storages(conn)
    }

    public func list(_ connection: Connection, storage: Storage, parentID: UInt32) async throws -> [FileNode] {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        return try await serialiser.list(conn, storageID: storage.rawID, parentID: parentID)
    }

    public func download(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        try await withMTPTransferProgress(progress) { box in
            try await serialiser.download(conn, itemID: node.itemID, to: destination, box: box)
        }
    }

    public func upload(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool = false) async throws -> UploadResult {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        return try await withMTPTransferProgress(progress) { box in
            try await serialiser.upload(conn, from: source, storageID: storage.rawID,
                                        parentID: parentID, box: box, overwrite: overwrite)
        }
    }

    public func uploadFolder(_ connection: Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool = false) async throws -> UploadResult {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        return try await withMTPTransferProgress(progress) { box in
            try await serialiser.uploadFolder(conn, from: source, storageID: storage.rawID,
                                              parentID: parentID, box: box, overwrite: overwrite)
        }
    }

    public func downloadFolder(_ connection: Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {
        guard node.isFolder else { throw CocoaError(.fileReadUnknown) }
        try await downloadWithOverallProgress(connection, nodes: [node], to: destination, progress: progress)
    }

    public func makeFolder(_ connection: Connection, name: String, storage: Storage, parentID: UInt32) async throws {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        try await serialiser.makeFolder(conn, name: name, storageID: storage.rawID, parentID: parentID)
    }

    public func delete(_ connection: Connection, items: [FileNode]) async throws {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        try await serialiser.delete(conn, items: items)
    }

    public func rename(_ connection: Connection, item: FileNode, to newName: String) async throws {
        guard let conn = connection as? MTPConnection else { throw TransportError.general("Invalid connection") }
        try await serialiser.rename(conn, item: item, to: newName)
    }
}
