import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct DownloadDestinationTests {
    private let dir = URL(fileURLWithPath: "/tmp/downloads")

    private func node(_ name: String, folder: Bool) -> FileNode {
        FileNode(itemID: 1, parentID: PathHelper.rootID, storageID: 1, name: name,
                 isFolder: folder, size: 0, modifiedDate: nil, filetype: folder ? 0 : 1)
    }

    @Test func freeNameIsUsedAsIs() {
        let url = DownloadDestination.uniqueDestination(in: dir, for: node("photo.jpg", folder: false)) { _ in false }
        #expect(url.lastPathComponent == "photo.jpg")
    }

    @Test func existingFileGetsNumberedSuffixBeforeExtension() {
        let taken: Set<String> = ["photo.jpg", "photo (2).jpg"]
        let url = DownloadDestination.uniqueDestination(in: dir, for: node("photo.jpg", folder: false)) { taken.contains($0.lastPathComponent) }
        #expect(url.lastPathComponent == "photo (3).jpg")
    }

    @Test func extensionlessFileGetsSuffixAtEnd() {
        let url = DownloadDestination.uniqueDestination(in: dir, for: node("README", folder: false)) { $0.lastPathComponent == "README" }
        #expect(url.lastPathComponent == "README (2)")
    }

    @Test func folderGetsSuffixAtEnd() {
        let url = DownloadDestination.uniqueDestination(in: dir, for: node("DCIM", folder: true)) { $0.lastPathComponent == "DCIM" }
        #expect(url.lastPathComponent == "DCIM (2)")
    }
}
