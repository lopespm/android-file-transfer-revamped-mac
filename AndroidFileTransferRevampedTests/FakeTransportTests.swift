import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct FakeTransportTests {
    private func makeTransport() async throws -> (FakeTransport, Connection, Storage) {
        let transport = FakeTransport()
        let devices = try await transport.enumerateDevices()
        #expect(devices.count == 1)
        let connection = try await transport.connect(devices[0])
        let storages = try await transport.storages(connection)
        #expect(storages.count == 1)
        return (transport, connection, storages[0])
    }

    @Test func browseRootAndNavigate() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        #expect(root.contains { $0.name == "DCIM" && $0.isFolder })
        #expect(root.contains { $0.name == "notes.txt" && !$0.isFolder })
        let dcim = try #require(root.first { $0.name == "DCIM" })
        let dcimContents = try await transport.list(connection, storage: storage, parentID: dcim.itemID)
        #expect(dcimContents.contains { $0.name == "IMG_2041.jpg" })
        #expect(dcimContents.contains { $0.name == "Camera" && $0.isFolder })
    }

    @Test func uploadThenCollision() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("upload.txt")
        try "hello".write(to: source, atomically: true, encoding: .utf8)

        let first = try await transport.upload(connection, from: source, to: storage, parentID: PathHelper.rootID, progress: { _, _ in })
        #expect(first == .uploaded)
        let second = try await transport.upload(connection, from: source, to: storage, parentID: PathHelper.rootID, progress: { _, _ in })
        #expect(second == .nameExists)
    }

    @Test func makeFolderRenameDelete() async throws {
        let (transport, connection, storage) = try await makeTransport()
        try await transport.makeFolder(connection, name: "Trips", storage: storage, parentID: PathHelper.rootID)
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let trips = try #require(root.first { $0.name == "Trips" })
        try await transport.rename(connection, item: trips, to: "Holidays")
        let renamed = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        #expect(renamed.contains { $0.name == "Holidays" })
        try await transport.delete(connection, items: [trips])
        let afterDelete = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        #expect(!afterDelete.contains { $0.itemID == trips.itemID })
    }

    @Test func uploadOverwriteReplacesExisting() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("replace.txt")
        try "v1".write(to: source, atomically: true, encoding: .utf8)
        let first = try await transport.upload(connection, from: source, to: storage, parentID: PathHelper.rootID, progress: { _, _ in })
        #expect(first == .uploaded)
        try "v2-longer".write(to: source, atomically: true, encoding: .utf8)
        let second = try await transport.upload(connection, from: source, to: storage, parentID: PathHelper.rootID, progress: { _, _ in }, overwrite: true)
        #expect(second == .uploaded)
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let matches = root.filter { $0.name == "replace.txt" }
        #expect(matches.count == 1)
        #expect(matches.first?.size == 9)
    }

    @Test func uploadFolderThenDownloadRoundTrip() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("Trip")
        let nested = folder.appendingPathComponent("Sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try "top".write(to: folder.appendingPathComponent("top.txt"), atomically: true, encoding: .utf8)
        try "deep".write(to: nested.appendingPathComponent("deep.txt"), atomically: true, encoding: .utf8)

        let result = try await transport.uploadFolder(connection, from: folder, to: storage, parentID: PathHelper.rootID, progress: { _, _ in })
        #expect(result == .uploaded)
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let uploaded = try #require(root.first { $0.name == "Trip" && $0.isFolder })
        let contents = try await transport.list(connection, storage: storage, parentID: uploaded.itemID)
        #expect(contents.contains { $0.name == "top.txt" })
        #expect(contents.contains { $0.name == "Sub" && $0.isFolder })
        let sub = try #require(contents.first { $0.name == "Sub" })
        let subContents = try await transport.list(connection, storage: storage, parentID: sub.itemID)
        #expect(subContents.contains { $0.name == "deep.txt" })

        let collision = try await transport.uploadFolder(connection, from: folder, to: storage, parentID: PathHelper.rootID, progress: { _, _ in })
        #expect(collision == .nameExists)

        let out = base.appendingPathComponent("out")
        try await transport.downloadFolder(connection, node: uploaded, to: out, progress: { _, _ in })
        #expect(try Data(contentsOf: out.appendingPathComponent("Trip/top.txt")) == Data("top".utf8))
        #expect(try Data(contentsOf: out.appendingPathComponent("Trip/Sub/deep.txt")) == Data("deep".utf8))
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("Trip/Sub/deep.txt").path))
    }

    @Test func downloadWritesFile() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let notes = try #require(root.first { $0.name == "notes.txt" })
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try await transport.download(connection, node: notes, to: destination, progress: { _, _ in })
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }
    private final class ProgressRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(UInt64, UInt64)] = []

        func record(_ sent: UInt64, _ total: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            values.append((sent, total))
        }

        var snapshot: [(UInt64, UInt64)] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    @Test(arguments: [false, true])
    func folderProgressCoversNestedFilesAndWholeSelection(includeExtraFile: Bool) async throws {
        let (transport, connection, storage) = try await makeTransport()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Trip")
        let nested = folder.appendingPathComponent("Sub")
        try FileManager.default.createDirectory(at: nested.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        // Equal sizes and completion-only callbacks expose ambiguous file boundaries.
        try Data([1, 2, 3, 4]).write(to: folder.appendingPathComponent("top.txt"))
        try Data([5, 6, 7, 8]).write(to: nested.appendingPathComponent("deep.txt"))
        try Data().write(to: nested.appendingPathComponent("zero.txt"))
        _ = try await transport.uploadFolder(connection, from: folder, to: storage,
                                             parentID: PathHelper.rootID, progress: { _, _ in })
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let uploaded = try #require(root.first { $0.name == "Trip" })
        let extra = try #require(root.first { $0.name == "notes.txt" })
        let nodes = includeExtraFile ? [uploaded, extra] : [uploaded]
        let expectedTotal: UInt64 = 8 + (includeExtraFile ? extra.size : 0)
        let out = base.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let recorder = ProgressRecorder()
        try await transport.downloadWithOverallProgress(connection, nodes: nodes, to: out,
                                                         progress: recorder.record)
        let values = recorder.snapshot
        #expect(values.first?.0 == 0)
        #expect(values.allSatisfy { $0.1 == expectedTotal })
        #expect(values.contains { $0.0 == 4 })
        #expect(values.last?.0 == expectedTotal)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0.0.0 <= $0.1.0 })
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("Trip/Sub/deep.txt").path))
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("Trip/Sub/Empty").path))
    }

    @Test func emptyFolderDownloadCreatesDirectory() async throws {
        let (transport, connection, storage) = try await makeTransport()
        let root = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let folder = try #require(root.first { $0.name == "Documents" })
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: out) }
        let recorder = ProgressRecorder()
        try await transport.downloadWithOverallProgress(connection, nodes: [folder], to: out,
                                                         progress: recorder.record)
        #expect(recorder.snapshot.allSatisfy { $0.0 == 0 && $0.1 == 0 })
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("Documents").path))
    }

}
