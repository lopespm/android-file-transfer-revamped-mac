import AndroidFileTransferRevampedCore
import SwiftUI
import AppKit

struct MainWindowView: View {
    @Bindable var deviceList: DeviceListViewModel
    @Bindable var browser: FileBrowserViewModel
    @Bindable var transfers: TransferViewModel
    var isDemo = false
    @State private var showNewFolder = false
    @State private var showTransfers = false
    @State private var renameTarget: FileNode?
    @State private var pendingDelete = false
    @State private var deleteItems: [FileNode] = []
    @State private var mutationRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            DevicePickerBar(deviceList: deviceList, browser: browser, isDemo: isDemo)

            if let diagnostic = deviceList.diagnostic ?? browser.diagnostic ?? transfers.diagnostic {
                DiagnosticsBanner(diagnostic: diagnostic) {
                    Task {
                        await deviceList.refresh()
                        if let device = deviceList.selectedDevice {
                            await browser.connect(to: device)
                        }
                    }
                }
            }

            if deviceList.selectedDevice == nil {
                EmptyStateView()
            } else {
                HStack(spacing: 0) {
                    StorageSidebar(browser: browser)
                    Divider()
                    VStack(spacing: 0) {
                        BreadcrumbBar(browser: browser)
                        Divider()
                        FileTableView(browser: browser, transfers: transfers) { node in
                            if node.isFolder {
                                Task { await browser.navigateInto(node) }
                            } else {
                                openFile(node)
                            }
                        } onDropFiles: { urls in
                            guard let connection = browserConnection, let storage = browser.currentStorage else { return }
                            transfers.upload(urls.map { PathHelper.localFileURL(from: $0) },
                                             connection: connection, storage: storage,
                                             parentID: browser.currentParentID)
                        } onRename: { node in
                            mutationRevision = browser.revision
                            renameTarget = node
                        } onDownload: { node in
                            downloadFromContextMenu(node)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text(browser.statusText).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !transfers.activeTransfers.isEmpty {
                    Button("\(transfers.activeTransfers.count) transfer\(transfers.activeTransfers.count == 1 ? "" : "s")…") {
                        showTransfers = true
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    mutationRevision = browser.revision
                    showNewFolder = true
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                }
                .disabled(browser.currentStorage == nil)
                .keyboardShortcut("n", modifiers: .command)
                .help("New Folder (⌘N)")

                Button {
                    mutationRevision = browser.revision
                    deleteItems = browser.selectedEntries
                    pendingDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(browser.selectedEntries.isEmpty)
                .keyboardShortcut(.delete, modifiers: .command)
                .help("Delete (⌘⌫)")

                Button {
                    downloadSelected()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(browser.selectedEntries.isEmpty)
                .keyboardShortcut("d", modifiers: .command)
                .help("Download selected (⌘D)")

                Button {
                    Task {
                        if browser.diagnostic != nil, let device = deviceList.selectedDevice {
                            await browser.recoverIfNeeded(to: device)
                        } else {
                            await browser.reload()
                        }
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh (⌘R)")

                Button {
                    showTransfers = true
                } label: {
                    Label("Transfers", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        .sheet(isPresented: $showNewFolder) {
            NewFolderSheet(isPresented: $showNewFolder) { name in
                Task { [mutationRevision] in
                    guard mutationRevision == browser.revision else { return }
                    await browser.makeFolder(named: name)
                }
            }
        }
        .sheet(isPresented: $showTransfers) {
            TransferSheet(transfers: transfers, isPresented: $showTransfers)
        }
        .sheet(item: Binding(
            get: { showTransfers ? nil : transfers.collision },
            set: { if $0 == nil { transfers.collision = nil } }
        )) { collision in
            CollisionSheet(transfers: transfers, collision: collision)
                .interactiveDismissDisabled()
        }
        .sheet(item: $renameTarget) { node in
            RenameSheet(node: node, isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) { newName in
                Task { [mutationRevision] in
                    guard mutationRevision == browser.revision else { return }
                    await browser.rename(node, to: newName)
                }
            }
        }
        .alert("Delete selected items?", isPresented: $pendingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { [deleteItems, mutationRevision] in
                    await browser.deleteConfirmed(deleteItems, revision: mutationRevision)
                }
            }
        } message: {
            Text("Permanently delete \(deleteItems.count) item(s), including folder contents? This cannot be undone.\n\(deleteItems.map(\.name).joined(separator: ", "))")
        }
        .onAppear {
            // Drag-out file promises: download lazily when the drop target
            // asks for the file. The handler resolves the connection
            // lazily at drop time — a connection captured here would be
            // stale (nil) before the first device connects.
            let browserBox = WeakBox(browser)
            let transfersBox = WeakBox(transfers)
            Task { await deviceFileExporter.register { file in
                guard let connection = await browserBox.value?.currentConnection() else {
                    throw CocoaError(.fileNoSuchFile)
                }
                guard let transfers = await transfersBox.value else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try await transfers.exportForDragOut(file, connection: connection)
            } }
            Task { await deviceDragExporter.register { payload in
                guard let connection = await browserBox.value?.currentConnection() else {
                    throw CocoaError(.fileNoSuchFile)
                }
                guard let transfers = await transfersBox.value else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try await transfers.exportForDragOut(payload, connection: connection)
            } }
            // Show the Transfers sheet as soon as a transfer starts,
            // so progress is visible immediately.
            transfers.onTransferStarted = { showTransfers = true }
            transfers.onUploadSucceeded = { [weak browser] storage, parentID in
                Task { @MainActor in
                    guard let browser, browser.currentStorage?.id == storage.id,
                          browser.currentParentID == parentID else { return }
                    await browser.reload()
                }
            }
        }
        .onChange(of: deviceList.selectedDevice) { _, newValue in
            Task {
                if let newValue {
                    await browser.connect(to: newValue)
                } else {
                    await browser.disconnect()
                }
            }
        }
        .task { await monitorDevices() }
    }

    private var browserConnection: (any Connection)? {
        // FileBrowserViewModel owns the connection; expose via a stored accessor.
        browser.connectionForTransfers
    }

    private func openFile(_ node: FileNode) {
        guard let connection = browserConnection else { return }
        transfers.download(node, connection: connection)
    }

    /// Downloads every selected entry (folders included), one transfer
    /// each. Falls back to the single selected row if the selection
    /// somehow has no entries.
    private func downloadSelected() {
        guard let connection = browserConnection else { return }
        let nodes = browser.selectedEntries
        guard !nodes.isEmpty else { return }
        transfers.download(nodes, connection: connection)
    }

    private func downloadFromContextMenu(_ node: FileNode) {
        if browser.selectedIDs.contains(node.itemID), browser.selectedIDs.count > 1 {
            downloadSelected()
        } else {
            guard let connection = browserConnection else { return }
            transfers.download(node, connection: connection)
        }
    }

    private func monitorDevices() async {
        while !Task.isCancelled {
            await deviceList.refresh()
            if let device = deviceList.selectedDevice, transfers.activeTransfers.isEmpty {
                await browser.recoverIfNeeded(to: device)
            }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
        }
    }
}

struct StorageSidebar: View {
    @Bindable var browser: FileBrowserViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("STORAGES")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            ForEach(browser.storages) { storage in
                Button {
                    Task { await browser.selectStorage(storage) }
                } label: {
                    HStack {
                        Image(systemName: storage.isRemovable ? "externaldrive" : "internaldrive")
                        Text(storage.label)
                        Spacer()
                        if browser.selectedStorage?.id == storage.id {
                            Image(systemName: "chevron.right")
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(browser.selectedStorage?.id == storage.id ? Color.accentColor.opacity(0.15) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(width: 220)
    }
}

struct BreadcrumbBar: View {
    @Bindable var browser: FileBrowserViewModel

    var body: some View {
        HStack(spacing: 4) {
            Button {
                Task { await browser.goBack() }
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(browser.pathStack.count <= 1)
            .accessibilityLabel("Back")

            ForEach(Array(browser.breadcrumbs.enumerated()), id: \.offset) { index, label in
                if index > 0 {
                    Text("›").foregroundStyle(.secondary)
                }
                Button(label) {
                    Task { await browser.navigateToBreadcrumb(index) }
                }
                .buttonStyle(.plain)
                .font(index == browser.breadcrumbs.count - 1 ? .headline : .body)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

struct EmptyStateView: View {
    var body: some View {
        ContentUnavailableView(
            "No Android device found",
            systemImage: "cable.connector",
            description: Text("Please connect your Android device with a USB cable to get started.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
