import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct FileListingTests {
    private func node(_ name: String, folder: Bool, id: UInt32) -> FileNode {
        FileNode(itemID: id, parentID: PathHelper.rootID, storageID: 1, name: name,
                 isFolder: folder, size: 0, modifiedDate: nil, filetype: folder ? 0 : 1)
    }

    @Test func foldersFirstThenCaseInsensitiveName() {
        let entries = [
            node("zebra.txt", folder: false, id: 1),
            node("Apple", folder: true, id: 2),
            node("banana.txt", folder: false, id: 3),
            node("Cherry", folder: true, id: 4),
        ]
        #expect(FileListing.sorted(entries).map(\.name) == ["Apple", "Cherry", "banana.txt", "zebra.txt"])
    }

    @Test func filterIsCaseInsensitiveSubstring() {
        let entries = FileListing.sorted([
            node("IMG_1.jpg", folder: false, id: 1),
            node("notes.txt", folder: false, id: 2),
            node("DCIM", folder: true, id: 3),
        ])
        #expect(FileListing.filtered(entries, searchText: "img").map(\.name) == ["IMG_1.jpg"])
        #expect(FileListing.filtered(entries, searchText: "TXT").map(\.name) == ["notes.txt"])
        #expect(FileListing.filtered(entries, searchText: "").count == 3)
        #expect(FileListing.filtered(entries, searchText: "zzz").isEmpty)
    }
}
