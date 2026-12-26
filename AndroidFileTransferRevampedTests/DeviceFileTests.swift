import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct DeviceFileTests {
    @Test func dragExportURLsAreRecognized() {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("android-file-transfer-revamped-drag-\(UUID().uuidString)", isDirectory: true)
        #expect(DeviceFile.isDragExportURL(temp))
        #expect(DeviceFile.isDragExportURL(temp.appendingPathComponent("photo.jpg")))
    }

    @Test func ordinaryFileURLsAreNotDragExports() {
        #expect(!DeviceFile.isDragExportURL(URL(fileURLWithPath: "/Users/test/Desktop/photo.jpg")))
        #expect(!DeviceFile.isDragExportURL(URL(string: "https://example.com/photo.jpg")!))
    }

    @Test func deviceFileRoundTripsThroughCodable() throws {
        let node = FileNode(itemID: 42, parentID: 7, storageID: 1, name: "photo.jpg",
                            isFolder: false, size: 123, modifiedDate: nil, filetype: 0)
        let file = DeviceFile(node: node)
        let data = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(DeviceFile.self, from: data)
        #expect(decoded.node == node)
        #expect(decoded.id == 42)
    }
}
