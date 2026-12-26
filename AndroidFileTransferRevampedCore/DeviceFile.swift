import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A device entry offered as a drag-out payload. The file is not downloaded
/// when the drag starts — only when the drop target asks for it (a file
/// promise), so dragging is instant and cancelling the drag costs nothing.
public struct DeviceFile: Identifiable, Sendable, Codable {
    public let node: FileNode
    public var id: UInt32 { node.itemID }

    public init(node: FileNode) {
        self.node = node
    }

    /// True for URLs produced by a drag-out export (temp `android-file-transfer-revamped-drag-*`
    /// directories). The file-list drop destination must ignore these:
    /// they are the app's own exports, not Finder files to upload.
    public static func isDragExportURL(_ url: URL) -> Bool {
        DragExport.isExportURL(url)
    }

}

/// A drag-out payload containing all rows selected for the drag.
public struct DeviceDragPayload: Identifiable, Sendable, Codable {
    public let nodes: [FileNode]
    public var id: String {
        nodes.map(\.itemID).map(String.init).joined(separator: "-")
    }

    public init(nodes: [FileNode]) {
        self.nodes = nodes
    }
}

extension DeviceDragPayload: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .item) { payload in
            let url = try await deviceDragExporter.export(payload)
            return SentTransferredFile(url)
        }
    }
}

public actor DeviceDragExporter {
    private var handler: (@Sendable (DeviceDragPayload) async throws -> URL)?

    public func register(_ handler: @escaping @Sendable (DeviceDragPayload) async throws -> URL) {
        self.handler = handler
    }

    public func export(_ payload: DeviceDragPayload) async throws -> URL {
        guard let handler else { throw CocoaError(.fileNoSuchFile) }
        return try await handler(payload)
    }
}

public let deviceDragExporter = DeviceDragExporter()

extension DeviceFile: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .item) { file in
            let url = try await deviceFileExporter.export(file)
            return SentTransferredFile(url)
        }
    }
}

/// Bridges the `Transferable` export closure (which runs off the main actor)
/// to the app's `TransferViewModel`. Registered once at launch.
public actor DeviceFileExporter {
    private var handler: (@Sendable (DeviceFile) async throws -> URL)?

    public func register(_ handler: @escaping @Sendable (DeviceFile) async throws -> URL) {
        self.handler = handler
    }

    public func export(_ file: DeviceFile) async throws -> URL {
        guard let handler else { throw CocoaError(.fileNoSuchFile) }
        return try await handler(file)
    }
}

public let deviceFileExporter = DeviceFileExporter()

/// Weak, `Sendable` holder so the drag-out export handler can reach the
/// app's view models without capturing non-`Sendable` `@MainActor` classes.
public final class WeakBox<T: AnyObject>: @unchecked Sendable {
    public weak var value: T?
    public init(_ value: T) { self.value = value }
}
