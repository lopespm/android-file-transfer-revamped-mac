import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

@MainActor
struct FileBrowserNavigationTests {
    @Test func lockedStartupRecoversWithoutUSBIdentityChange() async {
        let availability = DeviceAvailability()
        let transport = ListingTransport(failFolders: false, availability: availability)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        #expect(browser.diagnostic != nil)
        #expect(browser.currentConnection() == nil)
        #expect(browser.storages.isEmpty)

        await availability.unlock()
        await browser.recoverIfNeeded(to: transport.device)
        #expect(browser.diagnostic == nil)
        #expect(browser.entries == [transport.folder])
        #expect(browser.breadcrumbs == ["Storage"])
        #expect(await availability.opens == 2)
        await browser.recoverIfNeeded(to: transport.device)
        #expect(await availability.opens == 2)
    }

    @Test func folderFailureRecoversWithFreshSession() async throws {
        let transport = ListingTransport(failFolders: true)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        await browser.navigateInto(try #require(browser.entries.first))
        #expect(browser.diagnostic != nil)
        await browser.recoverIfNeeded(to: transport.device)
        #expect(browser.diagnostic == nil)
        #expect(browser.entries == [transport.folder])
        #expect(!browser.isLoading)
    }

    @Test func failedNavigationKeepsPathAndContentsTogether() async throws {
        let transport = ListingTransport(failFolders: true)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        let rootEntries = browser.entries
        let folder = try #require(rootEntries.first)
        await browser.navigateInto(folder)
        await browser.navigateInto(folder)
        #expect(browser.breadcrumbs == ["Storage"])
        #expect(browser.entries == rootEntries)
        #expect(browser.diagnostic != nil)
        #expect(!browser.isLoading)
    }

    @Test func repeatedClicksDuringLoadCannotDuplicateBreadcrumbs() async throws {
        let transport = ListingTransport(failFolders: false)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        let folder = try #require(browser.entries.first)
        let navigation = Task { await browser.navigateInto(folder) }
        while !browser.isLoading { await Task.yield() }
        await browser.navigateInto(folder)
        await navigation.value
        #expect(browser.breadcrumbs == ["Storage", "pedro"])
        #expect(browser.entries.isEmpty)
        await browser.navigateInto(folder)
        #expect(browser.breadcrumbs == ["Storage", "pedro"])
        await browser.goBack()
        #expect(browser.breadcrumbs == ["Storage"])
        #expect(browser.entries == [transport.folder])
    }

    @Test func disconnectDiscardsPendingListing() async throws {
        let transport = ListingTransport(failFolders: false)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        let folder = try #require(browser.entries.first)
        let navigation = Task { await browser.navigateInto(folder) }
        while !browser.isLoading { await Task.yield() }
        await browser.disconnect()
        await navigation.value
        #expect(browser.pathStack.isEmpty)
        #expect(browser.entries.isEmpty)
        #expect(!browser.isLoading)
    }
}

private struct ListingTransport: DeviceTransport {
    struct Session: Connection {}
    let failFolders: Bool
    var availability: DeviceAvailability? = nil
    var children: [FileNode] = []
    let device = Device(busLocation: 1, devnum: 1, vendor: "Test", product: "Phone")
    let storage = Storage(rawID: 1, label: "Storage", totalBytes: 100, freeBytes: 50)
    let folder = FileNode(itemID: 42, parentID: PathHelper.rootID, storageID: 1,
                          name: "pedro", isFolder: true, size: 0, modifiedDate: nil, filetype: 0)

    func enumerateDevices() async throws -> [Device] { [device] }
    func connect(_ device: Device) async throws -> any Connection {
        await availability?.opened()
        return Session()
    }
    func storages(_ connection: any Connection) async throws -> [Storage] {
        if let availability, await availability.locked { return [] }
        return [storage]
    }
    func list(_ connection: any Connection, storage: Storage, parentID: UInt32) async throws -> [FileNode] {
        if parentID == PathHelper.rootID { return [folder] }
        try await Task.sleep(for: .milliseconds(50))
        if failFolders { throw TransportError.general("Listing failed") }
        return children
    }
    func download(_ connection: any Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {
        // Simulate a device that reports success after sending only one byte.
        try Data([1]).write(to: destination, options: .withoutOverwriting)
    }
    func upload(_ connection: any Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool) async throws -> UploadResult { .uploaded }
    func uploadFolder(_ connection: any Connection, from source: URL, to storage: Storage, parentID: UInt32, progress: @escaping ProgressHandler, overwrite: Bool) async throws -> UploadResult { .uploaded }
    func downloadFolder(_ connection: any Connection, node: FileNode, to destination: URL, progress: @escaping ProgressHandler) async throws {}
    func makeFolder(_ connection: any Connection, name: String, storage: Storage, parentID: UInt32) async throws {}
    func delete(_ connection: any Connection, items: [FileNode]) async throws {}
    func rename(_ connection: any Connection, item: FileNode, to newName: String) async throws {}
}

private actor DeviceAvailability {
    var locked = true
    var opens = 0
    func unlock() { locked = false }
    func opened() { opens += 1 }
}

extension FileBrowserNavigationTests {
    @Test func staleDeleteCannotActOnNewSelectionOrReloadedListing() async throws {
        let transport = FakeTransport()
        let device = try #require(try await transport.enumerateDevices().first)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: device)
        let before = browser.entries
        let first = try #require(before.first)
        let second = try #require(before.last)
        browser.selectedIDs = [first.itemID, second.itemID]
        browser.searchText = first.name
        #expect(browser.selectedEntries == [first])
        browser.searchText = ""
        let revision = browser.revision
        browser.selectedIDs = [second.itemID]
        await browser.deleteConfirmed([first], revision: revision)
        await browser.reload()
        await browser.deleteConfirmed([second], revision: revision)
        await browser.reload()
        #expect(browser.entries == before)
        await browser.deleteConfirmed([second], revision: browser.revision)
        #expect(browser.entries == before.filter { $0 != second })
    }
}

extension FileBrowserNavigationTests {
    @Test(arguments: ["short", "cycle", "traversal", "wrongParent", "duplicate"])
    func incompleteFolderCannotReplaceLocalTree(fault: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = directory.appendingPathComponent("pedro")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let valuable = old.appendingPathComponent("original")
        try Data([42]).write(to: valuable)
        let child = FileNode(itemID: fault == "cycle" ? 42 : 43, parentID: fault == "wrongParent" ? 8 : 42,
                             storageID: 1, name: fault == "traversal" ? "../../escaped" : "data",
                             isFolder: fault == "cycle", size: fault == "short" ? 2 : 1,
                             modifiedDate: nil, filetype: 0)
        let transport = ListingTransport(failFolders: false, children: fault == "duplicate" ? [child, child] : [child])
        let connection = try await transport.connect(transport.device)
        let model = TransferViewModel(transport: transport)
        model.localConflictPrompt = { _ in .replace }
        await withCheckedContinuation { continuation in
            model.onTransferFinished = { continuation.resume() }
            model.download([transport.folder], connection: connection, to: directory)
        }
        guard case .failed = model.transfers.first?.state else {
            Issue.record("Accepted an invalid tree")
            return
        }
        #expect(try Data(contentsOf: valuable) == Data([42]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["pedro"])
    }
}

extension FileBrowserNavigationTests {
    @Test func recursiveSearchUsesCurrentFolderAndRestoresFullPath() async throws {
        let transport = FakeTransport()
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: try #require(try await transport.enumerateDevices().first))
        let root = browser.entries
        browser.searchText = "camera"
        while browser.isSearching { await Task.yield() }
        let camera = try #require(browser.visibleEntries.first)
        #expect(browser.displayName(for: camera) == "DCIM/Camera")
        try await transport.makeFolder(try #require(browser.currentConnection()), name: "Archive",
                                       storage: try #require(browser.currentStorage), parentID: camera.itemID)
        await browser.reload()
        browser.searchText = "ARCH"
        while browser.isSearching { await Task.yield() }
        let archive = try #require(browser.visibleEntries.first)
        #expect(browser.displayName(for: archive) == "DCIM/Camera/Archive")
        browser.selectedIDs = [archive.itemID]
        #expect(browser.selectedEntries == [archive])
        await browser.navigateInto(archive)
        #expect(browser.breadcrumbs == ["Internal storage", "DCIM", "Camera", "Archive"])
        #expect(browser.searchText.isEmpty)
        await browser.goBack()
        browser.searchText = "notes"
        while browser.isSearching { await Task.yield() }
        #expect(browser.visibleEntries.isEmpty)
        browser.searchText = ""
        #expect(browser.visibleEntries == [archive])
        await browser.navigateToBreadcrumb(0)
        browser.searchText = ".JPG"
        while browser.isSearching { await Task.yield() }
        #expect(browser.visibleEntries.map(\.name) == ["IMG_2041.jpg"])
        browser.searchText = ""
        #expect(browser.visibleEntries == root)
    }

    @Test func clearingSearchDiscardsPendingResults() async throws {
        let child = FileNode(itemID: 43, parentID: 42, storageID: 1, name: "photo.jpg",
                             isFolder: false, size: 2, modifiedDate: nil, filetype: 0)
        let transport = ListingTransport(failFolders: false, children: [child])
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        browser.searchText = "photo"
        #expect(browser.isSearching)
        await Task.yield()
        browser.searchText = ""
        #expect(!browser.isSearching)
        browser.searchText = "pedro"
        while browser.isSearching { await Task.yield() }
        #expect(browser.visibleEntries == [transport.folder])
        browser.searchText = "photo"
        #expect(browser.visibleEntries == [child])
    }

    @Test func failedSubfolderLeavesDirectMatchesAvailable() async {
        let transport = ListingTransport(failFolders: true)
        let browser = FileBrowserViewModel(transport: transport)
        await browser.connect(to: transport.device)
        browser.searchText = "ped"
        while browser.isSearching { await Task.yield() }
        #expect(browser.searchIncomplete)
        #expect(browser.visibleEntries == [transport.folder])
        #expect(browser.diagnostic == nil)
        browser.searchText = ""
        #expect(!browser.searchIncomplete)
    }
}
