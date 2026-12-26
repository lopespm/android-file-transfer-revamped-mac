import AndroidFileTransferRevampedCore
import SwiftUI

struct NewFolderSheet: View {
    @Binding var isPresented: Bool
    let onCreate: (String) -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Folder").font(.title.bold())
            TextField("Folder name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { createFolder() }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { createFolder() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!PathHelper.isValidName(name))
            }
        }
        .padding(24)
        .frame(width: 360)
    }

    private func createFolder() {
        guard PathHelper.isValidName(name) else { return }
        onCreate(name)
        isPresented = false
    }
}

struct RenameSheet: View {
    let node: FileNode
    @Binding var isPresented: Bool
    let onRename: (String) -> Void
    @State private var name = ""

    private func submit() {
        guard PathHelper.isValidName(name), name != node.name else { return }
        onRename(name)
        isPresented = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename").font(.title.bold())
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Rename") { submit() }
                .buttonStyle(.borderedProminent)
                .disabled(!PathHelper.isValidName(name) || name == node.name)
            }
        }
        .padding(24)
        .frame(width: 360)
        .onAppear { name = node.name }
    }
}

struct TransferSheet: View {
    @Bindable var transfers: TransferViewModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Transfers").font(.title.bold())
            ForEach(transfers.transfers) { transfer in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(transfer.sourceName).font(.headline)
                        Spacer()
                        Text(stateText(transfer)).font(.caption).foregroundStyle(.secondary)
                    }
                    // Indeterminate while the total is unknown (folder
                    // downloads report no total until files arrive).
                    if transfer.totalBytes > 0 {
                        ProgressView(value: transfer.fraction)
                    } else {
                        ProgressView()
                    }
                    HStack {
                        Text("\(Formatting.size(transfer.bytesTransferred)) of \(Formatting.size(transfer.totalBytes))")
                        Spacer()
                        Text(Formatting.rate(transfer.rateBytesPerSecond))
                        if !transfer.remainingText.isEmpty {
                            Text(transfer.remainingText)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if transfer.state == .inProgress {
                        Button(transfers.cancellingTransfers.contains(transfer.id) ? "Cancelling…" : "Cancel") {
                            transfers.cancel(transfer.id)
                        }
                        .disabled(transfers.cancellingTransfers.contains(transfer.id))
                    } else {
                        Button("Dismiss") { transfers.dismiss(transfer.id) }
                    }
                }
                Divider()
            }
            if transfers.transfers.isEmpty {
                Text("No transfers yet.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Close") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .sheet(item: Binding(
            get: { transfers.collision },
            set: { if $0 == nil { transfers.collision = nil } }
        )) { collision in
            CollisionSheet(transfers: transfers, collision: collision)
                .interactiveDismissDisabled()
        }
    }

    private func stateText(_ transfer: Transfer) -> String {
        switch transfer.state {
        case .inProgress: return "Copying \(transfer.sourceName) to \(transfer.destinationLabel)"
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .failed(let message): return "Failed: \(message)"
        }
    }
}

struct CollisionSheet: View {
    @Bindable var transfers: TransferViewModel
    let collision: TransferViewModel.CollisionPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Item already exists")
                .font(.title.bold())
            Text("An item named \(collision.source.lastPathComponent) already exists in this folder. Replace keeps the old item as an Android File Transfer Revamped Backup. Copy New gives the incoming item a new name.")
            HStack {
                Button("Cancel") { transfers.resolveCollision(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy New") { transfers.resolveCollision(.createNew) }
                Button("Replace") { transfers.resolveCollision(.replace) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}
