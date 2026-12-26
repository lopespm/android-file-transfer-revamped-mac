import AndroidFileTransferRevampedCore
import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class TransferViewModel {
    var transfers: [Transfer] = []
    private(set) var cancellingTransfers: Set<UUID> = []
    var collision: CollisionPrompt?
    var diagnostic: Diagnostic?

    struct CollisionPrompt: Identifiable {
        let id = UUID()
        let transferID: UUID
        let source: URL
        let isFolder: Bool
        let storage: Storage
        let parentID: UInt32
        let connection: any Connection
    }

    let transport: any DeviceTransport
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var dragTasks: [UUID: Task<URL, Error>] = [:]
    private var pendingCollisions: [CollisionPrompt] = []
    /// Called when a transfer starts.
    /// The UI uses it to surface the Transfers sheet immediately.
    var onTransferStarted: (@MainActor () -> Void)?
    var onUploadSucceeded: (@MainActor (Storage, UInt32) -> Void)?
    /// Called when a transfer finishes (completed, cancelled, or failed).
    /// The UI uses it to surface the Transfers sheet automatically.
    var onTransferFinished: (@MainActor () -> Void)?

    init(transport: any DeviceTransport) {
        self.transport = transport
    }

    var localConflictPrompt: ([String]) -> LocalConflictChoice = { names in
        TransferViewModel.promptForLocalConflict(itemNames: names)
    }

    enum LocalConflictChoice {
        case replace
        case createNew
        case cancel
    }

    /// Resolve conflicts for the entire selection before starting any downloads.
    func download(_ nodes: [FileNode], connection: any Connection) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        download(nodes, connection: connection, to: downloads)
    }

    func download(_ nodes: [FileNode], connection: any Connection, to directory: URL) {
        guard let plan = Self.planLocalTransfer(nodes, to: directory, prompt: localConflictPrompt) else { return }
        for (node, target) in zip(nodes, plan.targets) {
            startDownload(node, connection: connection, target: target)
        }
    }

    struct LocalTransferPlan {
        let targets: [LocalDownload]
        var destinations: [URL] { targets.map(\.destination) }
        let replace: Bool
    }

    static func planLocalTransfer(_ nodes: [FileNode], to directory: URL,
                                  prompt: ([String]) -> LocalConflictChoice) -> LocalTransferPlan? {
        guard nodes.allSatisfy({ PathHelper.isValidName($0.name) }) else { return nil }
        var reserved = Set<String>()
        let originals = nodes.map { LocalItem(directory.appendingPathComponent($0.name)) }
        let conflicts = nodes.indices.filter { i in
            !reserved.insert(nodes[i].name.lowercased()).inserted || originals[i] != nil
        }
        let choice = conflicts.isEmpty ? LocalConflictChoice.createNew : prompt(conflicts.map { nodes[$0].name })
        guard choice != .cancel else { return nil }
        reserved.removeAll()
        let targets = nodes.indices.map { i in
            let node = nodes[i]
            let destination = DownloadDestination.uniqueDestination(in: directory, for: node) { url in
                reserved.contains(url.lastPathComponent.lowercased())
                    || (LocalItem(url) != nil && !(choice == .replace && url.lastPathComponent == node.name && originals[i] != nil))
            }
            reserved.insert(destination.lastPathComponent.lowercased())
            return LocalDownload(destination: destination, replacing:
                choice == .replace && destination.lastPathComponent == node.name ? originals[i] : nil)
        }
        return LocalTransferPlan(targets: targets, replace: choice == .replace)
    }

    func download(_ node: FileNode, connection: any Connection) {
        download([node], connection: connection)
    }

    private func startDownload(_ node: FileNode, connection: any Connection, target: LocalDownload) {
        let transfer = Transfer(sourceName: node.name, destinationLabel: target.destination.deletingLastPathComponent().lastPathComponent)
        transfers.append(transfer)
        onTransferStarted?()
        let id = transfer.id
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks.removeValue(forKey: id)
                self.cancellingTransfers.remove(id)
            }
            do {
                try Task.checkCancellation()
                try await self.performDownload(node, connection: connection, target: target, transferID: id)
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].bytesTransferred = self.transfers[idx].totalBytes
                    self.transfers[idx].state = .completed
                    self.onTransferFinished?()
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = .cancelled
                    self.onTransferFinished?()
                }
            } catch let error as TransportError {
                if Task.isCancelled || error == .cancelled {
                    await MainActor.run {
                        guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                        self.transfers[idx].state = .cancelled
                        self.onTransferFinished?()
                    }
                    return
                }
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = .failed(error.localizedDescription)
                    self.diagnostic = error.diagnostic
                    self.onTransferFinished?()
                }
            } catch {
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
                    self.onTransferFinished?()
                }
            }
        }
    }

    /// Downloads a node into a fresh temp file and returns it, for drag-out
    /// file promises. The caller (the drop target) owns the file afterwards.
    /// Runs off the main actor: the export closure is invoked by the
    /// transfer system during a drop, and blocking the main actor here
    /// would stall the drag session.
    nonisolated func exportForDragOut(_ file: DeviceFile, connection: any Connection) async throws -> URL {
        try await exportForDragOut(DeviceDragPayload(nodes: [file.node]), connection: connection)
    }

    /// Exports one or more selected nodes for a Finder drag.
    nonisolated func exportForDragOut(_ payload: DeviceDragPayload, connection: any Connection, target: LocalDownload? = nil) async throws -> URL {
        let task = await startDragOutTransfer(payload, connection: connection, target: target)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func startDragOutTransfer(_ payload: DeviceDragPayload, connection: any Connection, target: LocalDownload?) -> Task<URL, Error> {
        let sourceName = payload.nodes.count == 1 ? payload.nodes[0].name : "\(payload.nodes.count) items"
        let transfer = Transfer(sourceName: sourceName, destinationLabel: "Finder")
        let transferID = transfer.id
        transfers.append(transfer)
        onTransferStarted?()
        let task = Task {
            defer {
                dragTasks.removeValue(forKey: transferID)
                cancellingTransfers.remove(transferID)
            }
            do {
                try Task.checkCancellation()
                if let target, payload.nodes.count == 1 {
                    try await performDownload(payload.nodes[0], connection: connection, target: target, transferID: transferID)
                    await completeDragOutTransfer(transferID: transferID)
                    return target.destination
                }
                let temp = DragExport.tempDirectory()
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
                var delivered = false
                defer { if !delivered { try? FileManager.default.removeItem(at: temp) } }
                guard let result = DragExport.exportDestination(in: temp, for: payload.nodes) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                let gate = ProgressGate { [weak self] sent, total in
                    Task { await self?.updateDragOutTransfer(transferID: transferID, sent: sent, total: total) }
                }
                try await transport.downloadWithOverallProgress(connection, nodes: payload.nodes,
                                                                to: temp, progress: gate.send)
                try Task.checkCancellation()
                gate.flush()
                await completeDragOutTransfer(transferID: transferID)
                delivered = true
                return result
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? TransportError) == .cancelled {
                    await cancelDragOutTransfer(transferID: transferID)
                    throw CancellationError()
                }
                let transportError = error as? TransportError
                await failDragOutTransfer(transferID: transferID,
                                          message: transportError?.localizedDescription ?? "Unknown error",
                                          diagnostic: transportError?.diagnostic)
                throw error
            }
        }
        dragTasks[transferID] = task
        return task
    }

    /// Downloads one node, reporting progress into the transfer row.
    /// Progress is throttled by a `ProgressGate` and applied on the
    /// main actor; the gate flushes the final value on completion.
    private func performDownload(_ node: FileNode, connection: any Connection, target: LocalDownload,
                                 transferID: UUID?) async throws {
        try Task.checkCancellation()
        let gate = ProgressGate { [weak self] sent, total in
            guard let self, let transferID else { return }
            Task { @MainActor in
                guard let idx = self.transfers.firstIndex(where: { $0.id == transferID }),
                      self.transfers[idx].state == .inProgress else { return }
                self.transfers[idx].bytesTransferred = max(self.transfers[idx].bytesTransferred, sent)
                self.transfers[idx].totalBytes = total
            }
        }
        try await target.write(name: node.name) { [transport] staging in
            try await transport.downloadWithOverallProgress(connection, nodes: [node], to: staging, progress: gate.send)
        }
        gate.flush()
    }

    @MainActor
    static func promptForLocalConflict(itemNames: [String]) -> LocalConflictChoice {
        let alert = NSAlert()
        alert.messageText = itemNames.count == 1 ? "Item already exists" : "Items already exist"
        alert.informativeText = "The destination already contains: \(itemNames.joined(separator: ", ")). Replace keeps the old item in the same folder under “Android File Transfer Revamped Backup” and a unique ID. Copy New gives incoming items new names."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Copy New")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .createNew
        case .alertSecondButtonReturn: return .replace
        default: return .cancel
        }
    }

    /// List the destination and resolve all overlaps before uploading any item.
    func upload(_ sources: [URL], connection: any Connection, storage: Storage, parentID: UInt32) {
        guard !sources.isEmpty else { return }
        Task {
            do {
                let siblings = try await transport.list(connection, storage: storage, parentID: parentID)
                var names = Set(siblings.map(\.name))
                let conflicts = sources.filter { !names.insert($0.lastPathComponent).inserted }
                let choice = conflicts.isEmpty ? LocalConflictChoice.createNew
                    : localConflictPrompt(conflicts.map(\.lastPathComponent))
                guard choice != .cancel else { return }
                var replaceable = Set(siblings.map(\.name))
                for source in sources {
                    startUpload(source, connection: connection, storage: storage, parentID: parentID,
                                choice: replaceable.remove(source.lastPathComponent) != nil ? choice : .createNew)
                }
            } catch {
                diagnostic = (error as? TransportError)?.diagnostic ?? .generic(error.localizedDescription)
            }
        }
    }

    func upload(_ source: URL, connection: any Connection, storage: Storage, parentID: UInt32) {
        upload([source], connection: connection, storage: storage, parentID: parentID)
    }

    private func startUpload(_ source: URL, connection: any Connection, storage: Storage, parentID: UInt32,
                             choice: LocalConflictChoice) {
        let isFolder = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let transfer = Transfer(sourceName: source.lastPathComponent, destinationLabel: storage.label)
        transfers.append(transfer)
        onTransferStarted?()
        let id = transfer.id
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.tasks.removeValue(forKey: id)
                self.cancellingTransfers.remove(id)
            }
            do {
                let result: UploadResult
                if choice == .createNew {
                    result = try await self.uploadNewCopy(CollisionPrompt(transferID: id, source: source,
                        isFolder: isFolder, storage: storage, parentID: parentID, connection: connection),
                        alwaysRename: false)
                } else {
                    result = try await self.performUpload(source, connection: connection, storage: storage,
                        parentID: parentID, isFolder: isFolder, overwrite: true, transferID: id)
                }
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    if result == .nameExists {
                        self.enqueueCollision(CollisionPrompt(transferID: id, source: source, isFolder: isFolder,
                                                             storage: storage, parentID: parentID, connection: connection))
                        self.transfers[idx].state = .cancelled
                    } else {
                        self.transfers[idx].state = .completed
                    }
                    self.onTransferFinished?()
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = .cancelled
                    self.onTransferFinished?()
                }
            } catch let error as TransportError {
                if Task.isCancelled || error == .cancelled {
                    if let idx = self.transfers.firstIndex(where: { $0.id == id }) {
                        self.transfers[idx].state = .cancelled
                        self.onTransferFinished?()
                    }
                    return
                }
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = .failed(error.localizedDescription)
                    self.diagnostic = error.diagnostic
                    self.onTransferFinished?()
                }
            } catch {
                await MainActor.run {
                    guard let idx = self.transfers.firstIndex(where: { $0.id == id }) else { return }
                    self.transfers[idx].state = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
                    self.onTransferFinished?()
                }
            }
        }
    }

    private func performUpload(_ source: URL, connection: any Connection, storage: Storage,
                               parentID: UInt32, isFolder: Bool, overwrite: Bool,
                               transferID: UUID?) async throws -> UploadResult {
        try Task.checkCancellation()
        let gate = ProgressGate { [weak self] sent, total in
            guard let self, let transferID else { return }
            Task { @MainActor in
                guard let idx = self.transfers.firstIndex(where: { $0.id == transferID }),
                      self.transfers[idx].state == .inProgress else { return }
                self.transfers[idx].bytesTransferred = sent
                self.transfers[idx].totalBytes = total
            }
        }
        let result: UploadResult
        if isFolder {
            result = try await transport.uploadFolder(connection, from: source, to: storage, parentID: parentID,
                                                      progress: gate.send, overwrite: overwrite)
        } else {
            result = try await transport.upload(connection, from: source, to: storage, parentID: parentID,
                                               progress: gate.send, overwrite: overwrite)
        }
        try Task.checkCancellation()
        gate.flush()
        if result == .uploaded {
            onUploadSucceeded?(storage, parentID)
        }
        return result
    }

    private func enqueueCollision(_ prompt: CollisionPrompt) {
        if collision == nil {
            collision = prompt
        } else {
            pendingCollisions.append(prompt)
        }
    }

    func resolveCollision(_ choice: CollisionChoice) {
        guard let prompt = collision else { return }
        collision = pendingCollisions.isEmpty ? nil : pendingCollisions.removeFirst()
        guard choice != .cancel else { return }
        if let idx = transfers.firstIndex(where: { $0.id == prompt.transferID }) {
            transfers[idx].state = .inProgress
        }
        tasks[prompt.transferID] = Task {
            defer {
                tasks.removeValue(forKey: prompt.transferID)
                cancellingTransfers.remove(prompt.transferID)
                onTransferFinished?()
            }
            do {
                let result: UploadResult
                if choice == .createNew {
                    result = try await uploadNewCopy(prompt)
                } else {
                    result = try await performUpload(prompt.source, connection: prompt.connection,
                                                    storage: prompt.storage, parentID: prompt.parentID,
                                                    isFolder: prompt.isFolder, overwrite: true,
                                                    transferID: prompt.transferID)
                }
                if let idx = transfers.firstIndex(where: { $0.id == prompt.transferID }) {
                    if result == .nameExists {
                        transfers[idx].state = .cancelled
                        enqueueCollision(prompt)
                    } else {
                        transfers[idx].bytesTransferred = transfers[idx].totalBytes
                        transfers[idx].state = .completed
                    }
                }
            } catch {
                if let idx = transfers.firstIndex(where: { $0.id == prompt.transferID }) {
                    transfers[idx].state = Task.isCancelled || error is CancellationError
                        || (error as? TransportError) == .cancelled ? .cancelled : .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Stage a renamed copy so the transport can preserve the original source name.
    private func uploadNewCopy(_ prompt: CollisionPrompt, alwaysRename: Bool = true) async throws -> UploadResult {
        let staging = DragExport.tempDirectory()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let name = prompt.source.lastPathComponent
        var staged: URL?
        for _ in 0..<16 {
            try Task.checkCancellation()
            let siblings = try await transport.list(prompt.connection, storage: prompt.storage, parentID: prompt.parentID)
            let names = Set(siblings.map { $0.name.lowercased() })
            if !alwaysRename && staged == nil && !names.contains(name.lowercased()) {
                let result = try await performUpload(prompt.source, connection: prompt.connection,
                    storage: prompt.storage, parentID: prompt.parentID, isFolder: prompt.isFolder,
                    overwrite: false, transferID: prompt.transferID)
                if result == .uploaded { return result }
            }
            let destination = DownloadDestination.uniqueDestination(in: staging, name: name, isFolder: prompt.isFolder) {
                $0.lastPathComponent == name || names.contains($0.lastPathComponent.lowercased())
                    || $0 == staged
            }
            if let previous = staged {
                try FileManager.default.moveItem(at: previous, to: destination)
            } else {
                try await Self.stageCopy(prompt.source, to: destination)
            }
            staged = destination
            let result = try await performUpload(destination, connection: prompt.connection,
                                                storage: prompt.storage, parentID: prompt.parentID,
                                                isFolder: prompt.isFolder, overwrite: false,
                                                transferID: prompt.transferID)
            if result == .uploaded { return result }
        }
        throw TransportError.nameExists
    }

    nonisolated private static func stageCopy(_ source: URL, to destination: URL) async throws {
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: source, to: destination)
    }

    enum CollisionChoice {
        case cancel, replace, createNew
    }

    func cancel(_ id: UUID) {
        guard tasks[id] != nil || dragTasks[id] != nil else { return }
        cancellingTransfers.insert(id)
        tasks[id]?.cancel()
        dragTasks[id]?.cancel()
    }

    func dismiss(_ id: UUID) {
        transfers.removeAll { $0.id == id }
    }

    var activeTransfers: [Transfer] {
        transfers.filter { $0.state == .inProgress }
    }

    nonisolated private func updateDragOutTransfer(transferID: UUID, sent: UInt64, total: UInt64) async {
        await MainActor.run {
            guard let idx = transfers.firstIndex(where: { $0.id == transferID }),
                  transfers[idx].state == .inProgress else { return }
            transfers[idx].bytesTransferred = max(transfers[idx].bytesTransferred, sent)
            transfers[idx].totalBytes = total
        }
    }

    nonisolated private func completeDragOutTransfer(transferID: UUID) async {
        await MainActor.run {
            guard let idx = transfers.firstIndex(where: { $0.id == transferID }) else { return }
            transfers[idx].bytesTransferred = transfers[idx].totalBytes
            transfers[idx].state = .completed
            onTransferFinished?()
        }
    }

    nonisolated private func cancelDragOutTransfer(transferID: UUID) async {
        await MainActor.run {
            guard let idx = transfers.firstIndex(where: { $0.id == transferID }) else { return }
            transfers[idx].state = .cancelled
            onTransferFinished?()
        }
    }

    nonisolated private func failDragOutTransfer(transferID: UUID, message: String, diagnostic: Diagnostic? = nil) async {
        await MainActor.run {
            guard let idx = transfers.firstIndex(where: { $0.id == transferID }) else { return }
            transfers[idx].state = .failed(message)
            if let diagnostic { self.diagnostic = diagnostic }
            onTransferFinished?()
        }
    }
}
