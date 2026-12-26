import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

@MainActor
struct TransferCancellationTests {
    @Test(arguments: [false, true])
    func uploadConflictChoicesPreserveOrReplaceExistingItem(isFolder: Bool) async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("conflict.txt")
        if isFolder {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data("child".utf8).write(to: source.appendingPathComponent("child.txt"))
        } else {
            try Data("original".utf8).write(to: source)
        }
        let model = TransferViewModel(transport: transport)
        func upload() async {
            await withCheckedContinuation { continuation in
                model.onTransferFinished = { continuation.resume() }
                model.upload(source, connection: connection, storage: storage, parentID: PathHelper.rootID)
            }
            model.onTransferFinished = nil
        }
        await upload()
        let original = try #require(try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
            .first(where: { $0.name == "conflict.txt" }))
        model.localConflictPrompt = { _ in .cancel }
        let count = model.transfers.count
        let cancelled = AsyncStream<Void>.makeStream()
        model.localConflictPrompt = { _ in
            cancelled.continuation.yield(())
            return .cancel
        }
        model.upload(source, connection: connection, storage: storage, parentID: PathHelper.rootID)
        var decisions = cancelled.stream.makeAsyncIterator()
        _ = await decisions.next()
        #expect(model.transfers.count == count)
        model.localConflictPrompt = { _ in .createNew }
        await upload()
        #expect(model.transfers.last?.state == .completed)
        let copied = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let copyName = isFolder ? "conflict.txt (2)" : "conflict (2).txt"
        let copy = try #require(copied.first(where: { $0.name == copyName }))
        #expect(copied.contains(where: { $0.itemID == original.itemID }))
        if isFolder {
            let children = try await transport.list(connection, storage: storage, parentID: copy.itemID)
            #expect(children.map(\.name) == ["child.txt"])
        }
        model.localConflictPrompt = { _ in .replace }
        await upload()
        let replaced = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let backup = try #require(replaced.first(where: { $0.itemID == original.itemID }))
        #expect(backup.name.hasPrefix("Android File Transfer Revamped Backup "))
        #expect(replaced.first(where: { $0.name == "conflict.txt" })?.itemID != original.itemID)
        #expect(replaced.filter { $0.name == "conflict.txt" }.count == 1)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func localBatchConflictDecisionPrecedesAllTransfers() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let nodes = try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
        let node = try #require(nodes.first(where: { !$0.isFolder }))
        let folder = try #require(nodes.first(where: { $0.isFolder }))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appendingPathComponent(node.name)
        try Data("keep".utf8).write(to: existing)
        let model = TransferViewModel(transport: transport)
        var prompts = 0
        model.localConflictPrompt = { names in
            prompts += 1
            #expect(names == [node.name])
            #expect(model.transfers.isEmpty)
            return .cancel
        }
        model.download([folder, node], connection: connection, to: directory)
        #expect(prompts == 1)
        #expect(model.transfers.isEmpty)
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
        let copy = try #require(TransferViewModel.planLocalTransfer([node, folder], to: directory) { _ in .createNew })
        #expect(copy.destinations[0] != existing)
        #expect(copy.destinations[1].lastPathComponent == folder.name)
        let replace = try #require(TransferViewModel.planLocalTransfer([node, folder], to: directory) { _ in .replace })
        #expect(replace.destinations[0] == existing)
        #expect(replace.replace)
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
    }

    @Test func cancellingUploadBatchDoesNotStartNonconflictingItems() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let existing = try #require(try await transport.list(connection, storage: storage, parentID: PathHelper.rootID).first)
        let model = TransferViewModel(transport: transport)
        let decisions = AsyncStream<Void>.makeStream()
        model.localConflictPrompt = { names in
            #expect(names == [existing.name])
            #expect(model.transfers.isEmpty)
            decisions.continuation.yield(())
            return .cancel
        }
        model.upload([URL(fileURLWithPath: "/unused-new-file"), URL(fileURLWithPath: "/").appendingPathComponent(existing.name)],
                     connection: connection, storage: storage, parentID: PathHelper.rootID)
        var iterator = decisions.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(model.transfers.isEmpty)
    }

    @Test func finderExportCanBeCancelledFromTransfersDialog() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let node = try #require(try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
            .first(where: { !$0.isFolder }))
        let model = TransferViewModel(transport: transport)
        model.onTransferStarted = {
            Task { @MainActor in
                if let id = model.transfers.first?.id { model.cancel(id) }
            }
        }
        do {
            _ = try await model.exportForDragOut(DeviceFile(node: node), connection: connection)
            Issue.record("Cancelled export returned a file")
        } catch is CancellationError {
            #expect(model.transfers.first?.state == .cancelled)
            #expect(model.activeTransfers.isEmpty)
            #expect(model.diagnostic == nil)
        }
    }

    @Test func cancellingFinderCallerCancelsTransfer() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let node = try #require(try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
            .first(where: { !$0.isFolder }))
        let model = TransferViewModel(transport: transport)
        let task = Task { try await model.exportForDragOut(DeviceFile(node: node), connection: connection) }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled caller returned a file")
        } catch is CancellationError {
            #expect(model.transfers.first?.state == .cancelled)
            #expect(model.activeTransfers.isEmpty)
        }
    }

    @Test func queuedUploadCancellationDoesNotReportFailure() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let model = TransferViewModel(transport: transport)
        await withCheckedContinuation { continuation in
            model.onTransferFinished = { continuation.resume() }
            model.onTransferStarted = {
                Task { @MainActor in
                    if let id = model.transfers.first?.id {
                        model.cancel(id)
                        #expect(model.cancellingTransfers.contains(id))
                    }
                }
            }
            model.upload(URL(fileURLWithPath: "/unused-cancelled-upload"), connection: connection,
                         storage: storage, parentID: PathHelper.rootID)
        }
        #expect(model.transfers.first?.state == .cancelled)
        #expect(model.activeTransfers.isEmpty)
        #expect(model.cancellingTransfers.isEmpty)
        #expect(model.diagnostic == nil)
    }

}

struct NativeTransferCancellationTests {
    @Test func cancellationReachesCallbackWithoutSwiftTaskContext() async throws {
        let started = AsyncStream<Void>.makeStream()
        let releaseCallback = DispatchSemaphore(value: 0)
        let callbackResult = AsyncStream<Int32>.makeStream()
        let task = Task {
            try await withMTPTransferProgress({ _, _ in }) { box in
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async {
                        started.continuation.yield(())
                        // Hold the native operation open until its caller cancels.
                        let ready = releaseCallback.wait(timeout: .now() + 5) == .success
                        let opaque = Unmanaged.passUnretained(box).toOpaque()
                        let result = ready ? mtpProgressCallback(100, 1_000, opaque) : -1
                        callbackResult.continuation.yield(result)
                        continuation.resume()
                    }
                }
            }
        }
        var starts = started.stream.makeAsyncIterator()
        _ = await starts.next()
        task.cancel()
        releaseCallback.signal()
        var results = callbackResult.stream.makeAsyncIterator()
        #expect(await results.next() == 1)
        do {
            try await task.value
            Issue.record("Native operation ignored cancellation")
        } catch is CancellationError {
            // Cancellation is also recognised if libmtp returns success or a generic error.
        }
    }

    @Test func callbackContinuesUntilExplicitlyCancelled() {
        let box = MTPTransferProgress { _, _ in }
        #expect(box.report(10, 100) == 0)
        box.cancel()
        #expect(box.report(20, 100) == 1)
        #expect(throws: CancellationError.self) { try box.checkCancellation() }
    }
}

@MainActor
struct LocalTransferSafetyTests {
    private let manager = FileManager.default
    private func temporaryFolder() throws -> URL {
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func node(_ name: String, id: UInt32 = 1) -> FileNode {
        FileNode(itemID: id, parentID: PathHelper.rootID, storageID: 1, name: name,
                 isFolder: false, size: 12, modifiedDate: nil, filetype: 0)
    }

    @Test(arguments: ["", ".", "..", "../escape", "/absolute", "a/b", "a\0b", "/\u{301}"])
    func rejectsInvalidNamesBeforePrompt(name: String) {
        let plan = TransferViewModel.planLocalTransfer([node(name)], to: manager.temporaryDirectory) { _ in
            Issue.record("Prompted for an unsafe path")
            return .replace
        }
        #expect(plan == nil)
    }

    @Test(arguments: [false, true])
    func interruptedReplacementKeepsOriginalAndCleansStaging(cancel: Bool) async throws {
        let dir = try temporaryFolder()
        defer { try? manager.removeItem(at: dir) }
        let original = dir.appendingPathComponent("archive")
        try manager.createDirectory(at: original, withIntermediateDirectories: false)
        let valuable = original.appendingPathComponent("only copy")
        try Data([1, 2, 3]).write(to: valuable)
        let target = LocalDownload(destination: original, replacing: try #require(LocalItem(original)))
        let operation = Task {
            try await target.write(name: "archive") { staging in
                try Data([4]).write(to: staging.appendingPathComponent("archive"))
                if cancel {
                    withUnsafeCurrentTask { $0?.cancel() }
                } else {
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            }
        }
        do {
            try await operation.value
            Issue.record("Published partial data")
        } catch {
            #expect(cancel ? error is CancellationError : (error as? CocoaError)?.code == .fileWriteOutOfSpace)
        }
        #expect(try Data(contentsOf: valuable) == Data([1, 2, 3]))
        #expect(try manager.contentsOfDirectory(atPath: dir.path) == ["archive"])
    }

    @Test(arguments: [false, true])
    func lateConflictCannotInheritReplace(known: Bool) async throws {
        let dir = try temporaryFolder()
        defer { try? manager.removeItem(at: dir) }
        let file = dir.appendingPathComponent("photo")
        if known { try Data([0]).write(to: file) }
        let target = LocalDownload(destination: file, replacing: LocalItem(file))
        try Data([8, 9]).write(to: file, options: .atomic)
        do {
            try await target.write(name: "photo") { stage in
                try Data([4]).write(to: stage.appendingPathComponent("photo"))
            }
            Issue.record("Replaced a late arrival")
        } catch {
            #expect(try Data(contentsOf: file) == Data([8, 9]))
        }
    }

    @Test func duplicateBatchDoesNotReplaceUnpromptedSuffix() throws {
        let dir = try temporaryFolder()
        defer { try? manager.removeItem(at: dir) }
        try Data([1]).write(to: dir.appendingPathComponent("a (2).txt"))
        let plan = try #require(TransferViewModel.planLocalTransfer([node("a.txt"), node("a.txt", id: 2)],
            to: dir) { _ in .replace })
        #expect(plan.destinations.map(\.lastPathComponent) == ["a.txt", "a (3).txt"])
    }

    @Test func finderReplacementPreservesBothVersions() async throws {
        let dir = try temporaryFolder()
        defer { try? manager.removeItem(at: dir) }
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let connection = try await transport.connect(device)
        let storage = try #require(try await transport.storages(connection).first)
        let file = dir.appendingPathComponent("binary")
        let bytes = Data((0..<8193).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: file)
        _ = try await transport.upload(connection, from: file, to: storage, parentID: PathHelper.rootID,
                                       progress: { _, _ in })
        let item = try #require(try await transport.list(connection, storage: storage, parentID: PathHelper.rootID)
            .first { $0.name == "binary" })
        try Data([42]).write(to: file)
        let plan = try #require(TransferViewModel.planLocalTransfer([item], to: dir) { _ in .replace })
        let model = TransferViewModel(transport: transport)
        _ = try await model.exportForDragOut(DeviceDragPayload(nodes: [item]), connection: connection,
                                             target: plan.targets[0])
        let backup = try #require(try manager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("Android File Transfer Revamped Backup ") })
        #expect(try Data(contentsOf: backup) == Data([42]))
        #expect(try Data(contentsOf: file) == bytes)
        #expect(model.transfers.first?.state == .completed)
    }
}
