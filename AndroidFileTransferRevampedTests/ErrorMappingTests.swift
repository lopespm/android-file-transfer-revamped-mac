import CLibMTP
import Testing
@testable import AndroidFileTransferRevampedCore

struct ErrorMappingTests {
    @Test func bridgeCodesMapToTypedErrors() {
        #expect(TransportError.fromBridge(MTP_ERR_NO_DEVICE, rawError: "x") == .noDevice)
        #expect(TransportError.fromBridge(MTP_ERR_OPEN_FAILED, rawError: "x") == .openFailed)
        #expect(TransportError.fromBridge(MTP_ERR_NOT_INITIALIZED, rawError: "x") == .notInitialized)
        #expect(TransportError.fromBridge(MTP_ERR_STORAGE_NOT_FOUND, rawError: "x") == .storageNotFound)
        #expect(TransportError.fromBridge(MTP_ERR_PERMISSION, rawError: "x") == .permissionDenied)
        #expect(TransportError.fromBridge(MTP_ERR_CANCELLED, rawError: "x") == .cancelled)
        #expect(TransportError.fromBridge(MTP_ERR_NAME_EXISTS, rawError: "x") == .nameExists)
        #expect(TransportError.fromBridge(MTP_ERR_GENERAL, rawError: "boom") == .general("boom"))
    }

    @Test func diagnosticsNeverLeakRawText() {
        let diag = TransportError.fromBridge(MTP_ERR_GENERAL, rawError: "LIBMTP: raw internal detail").diagnostic
        #expect(!diag.title.contains("LIBMTP"))
        #expect(!diag.explanation.contains("LIBMTP"))
        #expect(diag.title == "Something went wrong")
    }

    @Test func noDeviceDiagnostic() {
        let diag = TransportError.noDevice.diagnostic
        #expect(diag.title == "No Android device found")
        #expect(diag.canRetry)
    }
}
