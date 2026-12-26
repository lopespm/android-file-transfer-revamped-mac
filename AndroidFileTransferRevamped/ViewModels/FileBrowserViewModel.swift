import AndroidFileTransferRevampedCore
import Foundation
import Observation

@MainActor
@Observable
final class FileBrowserViewModel {
    var storages: [Storage] = []
    var selectedStorage: Storage?
    var entries: [FileNode] = [] {
        didSet { cachedSelectedEntries = nil }
    }
    var selectedIDs: Set<UInt32> = [] {
        didSet { cachedSelectedEntries = nil }
    }
    private var cachedSelectedEntries: [FileNode]?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var descendants: [FileNode] = []
    @ObservationIgnored private var folders: [UInt32: FileNode] = [:]
    private var matches: [FileNode] = []
    private(set) var isSearching = false
    private(set) var searchIncomplete = false
    private var lastSelectedID: UInt32?
    var diagnostic: Diagnostic?
    var isLoading = false
    var searchText = "" {
        didSet {
            guard oldValue != searchText else { return }
            if oldValue.isEmpty || searchText.isEmpty {
                resetSearch()
            } else {
                // Reuse the current scan as the query changes.
                matches = FileListing.sorted(
                    FileListing.filtered(entries, searchText: searchText) +
                    FileListing.filtered(descendants, searchText: searchText)
                )
            }
            selectedIDs.formIntersection(visibleEntries.map(\.itemID))
            lastSelectedID = nil
        }
    }

    /// Breadcrumb stack: (storage, parentID, display path). Root is parentID 0xFFFFFFFF.
    private(set) var pathStack: [(storage: Storage, parentID: UInt32, label: String)] = []
    var currentParentID: UInt32 { pathStack.last?.parentID ?? PathHelper.rootID }
    var currentStorage: Storage? { pathStack.last?.storage ?? selectedStorage }
    var breadcrumbs: [String] { pathStack.map(\.label) }

    var revision: Int { listingRevision }
    private var listingRevision = 0

    private let transport: any DeviceTransport
    private var connection: (any Connection)?

    var connectionForTransfers: (any Connection)? { connection }

    /// The connection for the currently selected device, if any.
    /// Drag-out exports resolve it lazily at drop time, so a stale
    /// connection captured at launch can never be used.
    func currentConnection() -> (any Connection)? { connection }

    init(transport: any DeviceTransport) {
        self.transport = transport
    }

    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        searchIncomplete = false
        descendants = []
        folders = [:]
        matches = []
        guard !searchText.isEmpty, let connection, let storage = currentStorage else { return }
        matches = FileListing.filtered(entries, searchText: searchText)
        let roots = entries.filter(\.isFolder)
        guard !roots.isEmpty else { return }
        for folder in roots { folders[folder.itemID] = folder }
        isSearching = true
        searchTask = Task { [weak self, transport] in
            var queue = roots
            var index = 0
            var seen = Set(self?.pathStack.map(\.parentID) ?? [])
            seen.formUnion(self?.entries.map(\.itemID) ?? [])
            var batch: [FileNode] = []
            var lastUpdate = ContinuousClock.now
            while index < queue.count {
                guard !Task.isCancelled, self != nil else { return }
                let parent = queue[index].itemID
                index += 1
                do {
                    let children = try await transport.list(connection, storage: storage, parentID: parent)
                    guard !Task.isCancelled else { return }
                    for child in children {
                        guard child.storageID == storage.rawID, child.parentID == parent,
                              seen.insert(child.itemID).inserted else {
                            self?.searchIncomplete = true
                            continue
                        }
                        if child.isFolder {
                            queue.append(child)
                            self?.folders[child.itemID] = child
                        }
                        batch.append(child)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.searchIncomplete = true
                }
                // Limit table reloads while walking large device trees.
                if lastUpdate.duration(to: .now) >= .milliseconds(200) || index == queue.count {
                    self?.appendSearchBatch(batch)
                    batch.removeAll(keepingCapacity: true)
                    lastUpdate = .now
                }
            }
            self?.isSearching = false
        }
    }

    private func appendSearchBatch(_ batch: [FileNode]) {
        descendants.append(contentsOf: batch)
        let found = FileListing.filtered(batch, searchText: searchText)
        if !found.isEmpty { matches = FileListing.sorted(matches + found) }
    }

    private func ancestors(of node: FileNode) -> [FileNode] {
        var path: [FileNode] = []
        var parent = node.parentID
        while parent != currentParentID, let folder = folders[parent] {
            path.append(folder)
            parent = folder.parentID
        }
        return path.reversed()
    }

    func displayName(for node: FileNode) -> String {
        (ancestors(of: node).map(\.name) + [node.name]).joined(separator: "/")
    }

    func connect(to device: Device) async {
        let expected = listingRevision + 1
        await disconnect()
        guard expected == listingRevision else { return }
        let revision = listingRevision
        isLoading = true
        defer {
            if revision == listingRevision { isLoading = false }
        }
        do {
            let opened = try await transport.connect(device)
            guard revision == listingRevision else {
                await transport.disconnect(opened)
                return
            }
            connection = opened
            let available = try await transport.storages(opened)
            guard revision == listingRevision else { return }
            guard !available.isEmpty else { throw TransportError.storageNotFound }
            storages = available
            selectedStorage = available.first
            if let storage = selectedStorage {
                pathStack = [(storage, PathHelper.rootID, storage.label)]
            }
            diagnostic = nil
            isLoading = false
            await reload()
        } catch {
            guard revision == listingRevision else { return }
            let failedConnection = connection
            connection = nil
            storages = []
            selectedStorage = nil
            pathStack = []
            entries = []
            diagnostic = (error as? TransportError)?.diagnostic ?? .generic()
            if let failedConnection { await transport.disconnect(failedConnection) }
        }
    }

    /// USB identity may remain unchanged while Android temporarily denies MTP access.
    func recoverIfNeeded(to device: Device) async {
        guard diagnostic != nil, !isLoading else { return }
        await connect(to: device)
    }

    func disconnect() async {
        listingRevision += 1
        isLoading = false
        let oldConnection = connection
        connection = nil
        searchText = ""
        storages = []
        entries = []
        pathStack = []
        selectedStorage = nil
        selectedIDs = []
        lastSelectedID = nil
        if let oldConnection {
            await transport.disconnect(oldConnection)
        }
    }

    func selectStorage(_ storage: Storage) async {
        await load(path: [(storage, PathHelper.rootID, storage.label)])
    }

    func navigateInto(_ node: FileNode) async {
        guard !isLoading, node.isFolder, let storage = currentStorage,
              node.storageID == storage.rawID,
              visibleEntries.contains(node),
              !pathStack.contains(where: { $0.parentID == node.itemID }) else { return }
        let steps = (ancestors(of: node) + [node]).map { (storage, $0.itemID, $0.name) }
        await load(path: pathStack + steps)
    }

    func navigateToBreadcrumb(_ index: Int) async {
        guard pathStack.indices.contains(index) else { return }
        await load(path: Array(pathStack.prefix(through: index)))
    }

    func goBack() async {
        guard pathStack.count > 1 else { return }
        await load(path: Array(pathStack.dropLast()))
    }

    /// Finder-style selection: a plain click selects only that row,
    /// ⌘-click toggles one row, ⇧-click selects the range from the
    /// last clicked row.
    func select(id: UInt32, command: Bool, shift: Bool) {
        if shift, let anchor = lastSelectedID,
           let from = visibleEntries.firstIndex(where: { $0.itemID == anchor }),
           let to = visibleEntries.firstIndex(where: { $0.itemID == id }) {
            selectedIDs = Set(visibleEntries[Swift.min(from, to)...Swift.max(from, to)].map(\.itemID))
        } else if command {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
            } else {
                selectedIDs.insert(id)
            }
            lastSelectedID = id
        } else {
            selectedIDs = [id]
            lastSelectedID = id
        }
    }

    func reload() async {
        // A refresh must not supersede a folder change already in flight.
        guard !isLoading else { return }
        await load(path: pathStack, preserveSelection: true)
    }

    private func load(path: [(storage: Storage, parentID: UInt32, label: String)],
                      preserveSelection: Bool = false) async {
        guard let connection, let destination = path.last else { return }
        listingRevision += 1
        let revision = listingRevision
        isLoading = true
        defer {
            if revision == listingRevision { isLoading = false }
        }
        do {
            let listing = try await transport.list(connection, storage: destination.storage,
                                                   parentID: destination.parentID)
            guard revision == listingRevision else { return }
            // Commit the location and its contents together. Failed navigation
            // leaves both at the previous folder, so old rows cannot extend a new path.
            pathStack = path
            selectedStorage = destination.storage
            let previousSelection = preserveSelection ? Set(selectedEntries) : []
            entries = FileListing.sorted(listing)
            if preserveSelection {
                resetSearch()
            } else {
                searchText = ""
            }
            diagnostic = nil
            selectedIDs = Set(visibleEntries.filter { previousSelection.contains($0) }.map(\.itemID))
            if !preserveSelection { lastSelectedID = nil }
        } catch {
            guard revision == listingRevision else { return }
            diagnostic = (error as? TransportError)?.diagnostic ?? .generic()
        }
    }

    var visibleEntries: [FileNode] {
        searchText.isEmpty ? entries : matches
    }

    var selectedEntries: [FileNode] {
        if let cachedSelectedEntries {
            return cachedSelectedEntries
        }
        let result = visibleEntries.filter { selectedIDs.contains($0.itemID) }
        cachedSelectedEntries = result
        return result
    }

    func dragNodes(for node: FileNode) -> [FileNode] {
        if selectedIDs.contains(node.itemID), selectedIDs.count > 1 {
            return selectedEntries
        }
        return [node]
    }

    var statusText: String {
        guard let storage = currentStorage else { return "" }
        let available = Formatting.size(storage.freeBytes)
        if !searchText.isEmpty {
            let count = matches.count
            let progress = isSearching ? "Searching… " : ""
            let warning = searchIncomplete ? " · Some items could not be searched" : ""
            let selection = selectedIDs.isEmpty ? "" : " · \(selectedIDs.count) selected"
            return "\(progress)\(count) result\(count == 1 ? "" : "s")\(selection)\(warning)"
        }
        if selectedIDs.isEmpty {
            return "\(entries.count) item\(entries.count == 1 ? "" : "s"), \(available) available"
        }
        return "\(selectedIDs.count) of \(entries.count) selected, \(available) available"
    }

    // MARK: Mutations

    func makeFolder(named name: String) async -> Bool {
        guard let connection, let storage = currentStorage, PathHelper.isValidName(name) else { return false }
        do {
            try await transport.makeFolder(connection, name: name, storage: storage, parentID: currentParentID)
            await reload()
            return true
        } catch let error as TransportError {
            diagnostic = error.diagnostic
            return false
        } catch {
            diagnostic = .generic()
            return false
        }
    }

    func deleteConfirmed(_ items: [FileNode], revision: Int) async {
        guard let connection, revision == listingRevision, !isLoading,
              !items.isEmpty, items == selectedEntries else { return }
        do {
            try await transport.delete(connection, items: items)
            guard revision == listingRevision else { return }
            selectedIDs = []
            await reload()
        } catch {
            // MTP deletes one item at a time. Never leave already-deleted rows selected.
            guard revision == listingRevision else { return }
            selectedIDs = []
            await reload()
            if revision + 1 == listingRevision {
                diagnostic = (error as? TransportError)?.diagnostic ?? .generic()
            }
        }
    }

    func rename(_ node: FileNode, to newName: String) async -> Bool {
        guard let connection, visibleEntries.contains(node), PathHelper.isValidName(newName) else { return false }
        do {
            try await transport.rename(connection, item: node, to: newName)
            await reload()
            return true
        } catch let error as TransportError {
            diagnostic = error.diagnostic
            return false
        } catch {
            diagnostic = .generic()
            return false
        }
    }
}
