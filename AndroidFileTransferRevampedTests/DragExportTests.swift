import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct DragExportTests {
    private func node(_ name: String, folder: Bool) -> FileNode {
        FileNode(itemID: 1, parentID: PathHelper.rootID, storageID: 1, name: name,
                 isFolder: folder, size: 0, modifiedDate: nil, filetype: folder ? 0 : 1)
    }

    @Test func fileDestinationIsNamedFileInsideTempDir() {
        let temp = URL(fileURLWithPath: "/tmp/android-file-transfer-revamped-drag-abc")
        #expect(DragExport.destination(in: temp, for: node("photo.jpg", folder: false))
            .path == "/tmp/android-file-transfer-revamped-drag-abc/photo.jpg")
    }

    @Test func folderDestinationIsNamedFolderInsideTempDir() {
        let temp = URL(fileURLWithPath: "/tmp/android-file-transfer-revamped-drag-abc")
        #expect(DragExport.destination(in: temp, for: node("DCIM", folder: true))
            == temp.appendingPathComponent("DCIM"))
    }

    @Test func finderDropDirectoryGetsPromisedNodeName() throws {
        let dropDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("android-file-transfer-revamped-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dropDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dropDirectory) }
        #expect(DragExport.promisedDestination(in: dropDirectory, for: node("photo.jpg", folder: false))
            == dropDirectory.appendingPathComponent("photo.jpg"))
        #expect(DragExport.promisedDestination(in: dropDirectory, for: node("DCIM", folder: true))
            == dropDirectory.appendingPathComponent("DCIM", isDirectory: true))
    }

    @Test func promisedDestinationAcceptsFinalPathFromFinder() {
        let promisedPath = URL(fileURLWithPath: "/Users/me/Desktop/photo 2.jpg")
        #expect(DragExport.promisedDestination(
            in: promisedPath,
            for: node("photo.jpg", folder: false)
        ) == promisedPath)
    }

    @Test func tempDirectoriesAreUniqueAndMarked() {
        let a = DragExport.tempDirectory()
        let b = DragExport.tempDirectory()
        #expect(a != b)
        #expect(a.lastPathComponent.hasPrefix("android-file-transfer-revamped-drag-"))
    }

    @Test func exportURLsAreRecognized() {
        #expect(DragExport.isExportURL(URL(fileURLWithPath: "/tmp/android-file-transfer-revamped-drag-abc/photo.jpg")))
        #expect(!DragExport.isExportURL(URL(fileURLWithPath: "/Users/me/Desktop/photo.jpg")))
        #expect(!DragExport.isExportURL(URL(string: "https://example.com/android-file-transfer-revamped-drag-x")!))
    }

    @Test func multiNodeExportUsesIndividualDestinations() {
        let temp = URL(fileURLWithPath: "/tmp/android-file-transfer-revamped-drag-abc")
        let nodes = [node("photo.jpg", folder: false), node("notes.txt", folder: false)]
        #expect(DragExport.exportDestinations(in: temp, for: nodes) == [
            temp.appendingPathComponent("photo.jpg"),
            temp.appendingPathComponent("notes.txt")
        ])
        #expect(DragExport.exportDestination(in: temp, for: nodes) == nil)
    }

    @Test func emptyNodeExportIsRejected() {
        let temp = URL(fileURLWithPath: "/tmp/android-file-transfer-revamped-drag-abc")
        #expect(DragExport.exportDestination(in: temp, for: []) == nil)
    }
}
