import Testing
import Foundation
@testable import AndroidFileTransferRevampedCore

struct PathHelperTests {
    @Test func childAndParentPaths() {
        #expect(PathHelper.childPath("", "DCIM") == "DCIM")
        #expect(PathHelper.childPath("DCIM", "Camera") == "DCIM/Camera")
        #expect(PathHelper.parentPath("DCIM/Camera") == "DCIM")
        #expect(PathHelper.parentPath("DCIM") == "")
        #expect(PathHelper.lastComponent("DCIM/Camera") == "Camera")
        #expect(PathHelper.lastComponent("DCIM") == "DCIM")
    }

    @Test func validNames() {
        #expect(PathHelper.isValidName("IMG_2041.jpg"))
        #expect(!PathHelper.isValidName(""))
        #expect(!PathHelper.isValidName("a/b"))
        #expect(!PathHelper.isValidName("."))
        #expect(!PathHelper.isValidName(".."))
    }

    @Test func rootID() {
        #expect(PathHelper.rootID == 0xFFFF_FFFF)
    }

    @Test func localFileURLResolvesFileReferenceURL() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("payload.txt")
        try Data("hello".utf8).write(to: file)
        let reference = try #require((file as NSURL).fileReferenceURL() as URL?)

        let resolved = PathHelper.localFileURL(from: reference)

        #expect(resolved.isFileURL)
        #expect(FileManager.default.fileExists(atPath: resolved.path))
        #expect(resolved.lastPathComponent == "payload.txt")
    }
}
