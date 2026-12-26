import AndroidFileTransferRevampedCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// File list with Name / Last Modified / Size columns, single-click select,
/// double-click to open folder or download file, drag-in from Finder, and
/// drag-out to Finder (file promises — the download happens on drop).
struct FileTableView: View {
    @Bindable var browser: FileBrowserViewModel
    let transfers: TransferViewModel
    let onDoubleTap: (FileNode) -> Void
    let onDropFiles: ([URL]) -> Void
    var onRename: (FileNode) -> Void = { _ in }
    var onDownload: (FileNode) -> Void = { _ in }

    @State private var isDropTargeted = false

    var body: some View {
        MacFileTable(
            browser: browser, transfers: transfers,
            onDoubleTap: onDoubleTap,
            onRename: onRename,
            onDownload: onDownload,
            onDropFiles: onDropFiles,
            onDropTargeted: { isDropTargeted = $0 }
        )
        // Internal drags (rows dragged within this window) are
        // consumed here. Returning true prevents a file promise from
        // being materialized as a full device download on drop.
        .dropDestination(for: DeviceDragPayload.self, action: { _, _ in
            true
        }, isTargeted: { targeted in
            if targeted { isDropTargeted = false }
        })
        .overlay {
            if browser.visibleEntries.isEmpty && !browser.isLoading && browser.currentStorage != nil {
                if browser.isSearching {
                    ProgressView("Searching subfolders…")
                } else if browser.searchText.isEmpty {
                    ContentUnavailableView("This folder is empty", systemImage: "folder")
                } else {
                    ContentUnavailableView.search(text: browser.searchText)
                }
            }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                Text("Drop to upload")
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

private struct MacFileTable: NSViewRepresentable {
    let browser: FileBrowserViewModel
    let transfers: TransferViewModel
    let onDoubleTap: (FileNode) -> Void
    let onRename: (FileNode) -> Void
    let onDownload: (FileNode) -> Void
    let onDropFiles: ([URL]) -> Void
    let onDropTargeted: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(browser: browser, transfers: transfers, onDoubleTap: onDoubleTap,
                    onRename: onRename, onDownload: onDownload,
                    onDropFiles: onDropFiles, onDropTargeted: onDropTargeted)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.autoresizingMask = [.width, .height]

        let tableView = FileDropTableView(frame: .zero)
        tableView.headerView = NSTableHeaderView()
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.rowHeight = 30
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.style = .plain
        tableView.doubleAction = #selector(Coordinator.tableDoubleClicked(_:))
        tableView.target = context.coordinator
        tableView.menu = NSMenu()
        for (title, action) in [("Download", #selector(Coordinator.downloadClicked)),
                                ("Rename…", #selector(Coordinator.renameClicked))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = context.coordinator
            tableView.menu?.addItem(item)
        }
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.setDraggingSourceOperationMask([], forLocal: true)
        tableView.onDraggingExited = context.coordinator.draggingExited

        for (key, title, width, minimum) in [
            ("name", "Name", 360.0, 140.0),
            ("modified", "Last Modified", 176.0, 116.0),
            ("size", "Size", 100.0, 64.0)
        ] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = title
            column.minWidth = minimum
            column.width = width
            column.resizingMask = key == "name" ? [.autoresizingMask, .userResizingMask] : [.userResizingMask]
            column.headerCell.alignment = key == "size" ? .right : .left
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            tableView.addTableColumn(column)
        }
        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        context.coordinator.reloadEntries()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.browser = browser
        context.coordinator.onDoubleTap = onDoubleTap
        context.coordinator.onRename = onRename
        context.coordinator.onDownload = onDownload
        context.coordinator.onDropFiles = onDropFiles
        context.coordinator.onDropTargeted = onDropTargeted
        context.coordinator.reloadEntries()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var browser: FileBrowserViewModel
        let transfers: TransferViewModel
        var onDoubleTap: (FileNode) -> Void
        var onRename: (FileNode) -> Void
        var onDownload: (FileNode) -> Void
        var onDropFiles: ([URL]) -> Void
        var onDropTargeted: (Bool) -> Void
        weak var tableView: NSTableView?
        private var entries: [FileNode] = []
        private var dragDelegates: [DragPromiseDelegate] = []
        private var dragConflictPlan: DragConflictPlan?

        init(browser: FileBrowserViewModel, transfers: TransferViewModel,
             onDoubleTap: @escaping (FileNode) -> Void,
             onRename: @escaping (FileNode) -> Void,
             onDownload: @escaping (FileNode) -> Void,
             onDropFiles: @escaping ([URL]) -> Void,
             onDropTargeted: @escaping (Bool) -> Void) {
            self.browser = browser
            self.transfers = transfers
            self.onDoubleTap = onDoubleTap
            self.onRename = onRename
            self.onDownload = onDownload
            self.onDropFiles = onDropFiles
            self.onDropTargeted = onDropTargeted
        }

        private var updatingRows = false

        func reloadEntries() {
            updatingRows = true
            defer { updatingRows = false }
            let visible = sortedEntries(browser.visibleEntries)
            if entries != visible {
                entries = visible
                tableView?.reloadData()
            }
            guard let tableView else { return }
            var indexes = IndexSet()
            for (row, node) in entries.enumerated()
            where browser.selectedIDs.contains(node.itemID) {
                indexes.insert(row)
            }
            if tableView.selectedRowIndexes != indexes {
                tableView.selectRowIndexes(indexes, byExtendingSelection: false)
            }
        }

        private func sortedEntries(_ visible: [FileNode]) -> [FileNode] {
            guard let sort = tableView?.sortDescriptors.first else { return visible }
            switch sort.key {
            case "name":
                if sort.ascending { return visible }
                return visible.sorted { lhs, rhs in
                    if lhs.isFolder != rhs.isFolder { return lhs.isFolder }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedDescending
                }
            case "modified":
                return visible.sorted {
                    sortsBefore($0.modifiedDate, $1.modifiedDate, ascending: sort.ascending)
                }
            case "size":
                return visible.sorted {
                    sortsBefore($0.isFolder ? nil : $0.size, $1.isFolder ? nil : $1.size, ascending: sort.ascending)
                }
            default:
                return visible
            }
        }

        // Stable sorting keeps the existing name order for ties. Missing values stay at the bottom.
        private func sortsBefore<Value: Comparable>(_ lhs: Value?, _ rhs: Value?, ascending: Bool) -> Bool {
            guard let lhs else { return false }
            guard let rhs else { return true }
            return ascending ? lhs < rhs : lhs > rhs
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            reloadEntries()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView,
                       viewFor tableColumn: NSTableColumn?,
                       row: Int) -> NSView? {
            let node = entries[row]
            let id = tableColumn?.identifier.rawValue ?? ""
            let cell = tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("file-\(id)"),
                                          owner: nil) as? NSTableCellView
                ?? NSTableCellView()
            cell.identifier = NSUserInterfaceItemIdentifier("file-\(id)")

            if id == "name" {
                let imageView = cell.imageView ?? NSImageView(frame: .zero)
                imageView.translatesAutoresizingMaskIntoConstraints = false
                imageView.image = NSImage(systemSymbolName: node.iconName, accessibilityDescription: nil)
                imageView.contentTintColor = node.isFolder ? .systemBlue : .secondaryLabelColor
                if cell.imageView == nil {
                    cell.imageView = imageView
                    cell.addSubview(imageView)
                    NSLayoutConstraint.activate([
                        imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                        imageView.widthAnchor.constraint(equalToConstant: 20),
                        imageView.heightAnchor.constraint(equalToConstant: 20),
                        imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                    ])
                }
            }

            let textField = cell.textField ?? NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.stringValue = id == "name" ? browser.displayName(for: node)
                : id == "modified" ? Formatting.date(node.modifiedDate)
                : (node.isFolder ? "--" : Formatting.size(node.size))
            cell.toolTip = id == "name" ? textField.stringValue : nil
            textField.lineBreakMode = id == "name" && node.parentID != browser.currentParentID
                ? .byTruncatingMiddle : .byTruncatingTail
            textField.textColor = id == "name" ? .labelColor : .secondaryLabelColor
            textField.alignment = id == "size" ? .right : .left
            if cell.textField == nil {
                cell.textField = textField
                cell.addSubview(textField)
                NSLayoutConstraint.activate([
                    textField.leadingAnchor.constraint(
                        equalTo: id == "name" ? (cell.imageView?.trailingAnchor ?? cell.leadingAnchor) : cell.leadingAnchor,
                        constant: id == "name" ? 8 : 6
                    ),
                    textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                    textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updatingRows, let tableView = notification.object as? NSTableView else { return }
            let ids = Set(tableView.selectedRowIndexes.compactMap {
                entries.indices.contains($0) ? entries[$0].itemID : nil
            })
            if browser.selectedIDs != ids {
                browser.selectedIDs = ids
            }
        }

        func tableView(_ tableView: NSTableView,
                       pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let node = entries[row]
            guard let connection = browser.currentConnection(), PathHelper.isValidName(node.name) else { return nil }
            let provider = NSFilePromiseProvider()
            provider.fileType = node.isFolder
                ? UTType.folder.identifier
                : (UTType(filenameExtension: (node.name as NSString).pathExtension)?.identifier
                   ?? UTType.data.identifier)
            if dragConflictPlan == nil {
                let selected = entries.filter { browser.selectedIDs.contains($0.itemID) }
                dragConflictPlan = DragConflictPlan(nodes: selected.contains(node) ? selected : [node])
            }
            let delegate = DragPromiseDelegate(node: node, conflictPlan: dragConflictPlan!, connection: connection, transfers: transfers)
            dragDelegates.append(delegate)
            provider.delegate = delegate
            return provider
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragConflictPlan = nil
        }

        func tableView(_ tableView: NSTableView,
                       validateDrop info: NSDraggingInfo,
                       proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard !info.isDraggingFrom(tableView),
                  !externalFileURLs(from: info.draggingPasteboard).isEmpty else {
                onDropTargeted(false)
                return []
            }
            tableView.setDropRow(-1, dropOperation: .on)
            onDropTargeted(true)
            return .copy
        }

        func tableView(_ tableView: NSTableView,
                       acceptDrop info: NSDraggingInfo,
                       row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            onDropTargeted(false)
            guard !info.isDraggingFrom(tableView) else { return false }
            let urls = externalFileURLs(from: info.draggingPasteboard)
            guard !urls.isEmpty else { return false }
            onDropFiles(urls)
            return true
        }

        func draggingExited() {
            onDropTargeted(false)
        }

        private var clickedNode: FileNode? {
            guard let row = tableView?.clickedRow, entries.indices.contains(row),
                  browser.visibleEntries.contains(entries[row]) else { return nil }
            return entries[row]
        }

        @objc func renameClicked() {
            if let clickedNode { onRename(clickedNode) }
        }

        @objc func downloadClicked() {
            if let clickedNode { onDownload(clickedNode) }
        }

        @objc func tableDoubleClicked(_ sender: NSTableView) {
            guard entries.indices.contains(sender.clickedRow) else { return }
            onDoubleTap(entries[sender.clickedRow])
        }

        private func externalFileURLs(from pasteboard: NSPasteboard) -> [URL] {
            let urls = (pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [NSURL] ?? []).map { $0 as URL }
            return urls.filter { !DeviceFile.isDragExportURL($0) }
        }
    }
}

private final class FileDropTableView: NSTableView {
    var onDraggingExited: (() -> Void)?

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDraggingExited?()
        super.draggingExited(sender)
    }
}

private extension NSDraggingInfo {
    func isDraggingFrom(_ tableView: NSTableView) -> Bool {
        draggingSource as? NSTableView === tableView
    }
}

/// Every promise in a Finder drag shares one decision for the entire selection.
@MainActor
private final class DragConflictPlan {
    let nodes: [FileNode]
    private var resolved = false
    private var plan: TransferViewModel.LocalTransferPlan?

    init(nodes: [FileNode]) { self.nodes = nodes }

    func destination(for node: FileNode, at destination: URL) -> LocalDownload? {
        if destination.lastPathComponent != node.name {
            // Finder can supply a pre-disambiguated filename for the promise.
            return LocalDownload(destination: destination, replacing: nil)
        }
        if !resolved {
            plan = TransferViewModel.planLocalTransfer(nodes, to: destination.deletingLastPathComponent()) {
                TransferViewModel.promptForLocalConflict(itemNames: $0)
            }
            resolved = true
        }
        guard let plan, let index = nodes.firstIndex(where: { $0.itemID == node.itemID }) else { return nil }
        return plan.targets[index]
    }
}

private final class DragPromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private let node: FileNode
    private let conflictPlan: DragConflictPlan

    private let connection: any Connection
    private let transfers: TransferViewModel

    init(node: FileNode, conflictPlan: DragConflictPlan, connection: any Connection, transfers: TransferViewModel) {
        self.connection = connection
        self.transfers = transfers
        self.node = node
        self.conflictPlan = conflictPlan
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider,
                             fileNameForType fileType: String) -> String {
        node.name
    }

    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider,
                                        writePromiseTo url: URL,
                                        completionHandler: @escaping @Sendable (Error?) -> Void) {
        let node = self.node
        let conflictPlan = self.conflictPlan
        let connection = self.connection
        let transfers = self.transfers
        Task {
            do {
                let destination = DragExport.promisedDestination(in: url, for: node)
                guard let resolvedDestination = await MainActor.run(body: {
                    conflictPlan.destination(for: node, at: destination)
                }) else {
                    completionHandler(CocoaError(.userCancelled))
                    return
                }
                _ = try await transfers.exportForDragOut(DeviceDragPayload(nodes: [node]),
                                                         connection: connection, target: resolvedDestination)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}
