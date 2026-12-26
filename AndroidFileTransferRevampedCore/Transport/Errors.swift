import Foundation
import CLibMTP

/// Typed transport errors. Raw libmtp text is logged, never shown.
public enum TransportError: Error, LocalizedError, Sendable, Equatable {
    case noDevice
    case openFailed
    case notInitialized
    case storageNotFound
    case permissionDenied
    case cancelled
    case nameExists
    case general(String)

    public var diagnostic: Diagnostic {
        switch self {
        case .noDevice: return .noDevice()
        case .openFailed, .notInitialized: return .notInitialized()
        case .storageNotFound: return .storageNotFound()
        case .permissionDenied: return .permissionDenied()
        case .cancelled: return Diagnostic(title: "Transfer cancelled", explanation: "The transfer was cancelled.", suggestedAction: "", canRetry: false)
        case .nameExists: return Diagnostic(title: "A file or folder with that name already exists", explanation: "Choose Replace or Skip.", suggestedAction: "", canRetry: false)
        case .general: return .generic()
        }
    }

    public var errorDescription: String? {
        switch self {
        case .noDevice: return "No MTP device detected"
        case .openFailed: return "Failed to open device"
        case .notInitialized: return "Device is not initialised"
        case .storageNotFound: return "Storage not found"
        case .permissionDenied: return "Access denied"
        case .cancelled: return "Cancelled"
        case .nameExists: return "Name already exists"
        case .general(let detail): return detail
        }
    }
}

extension TransportError {
    /// Map a C bridge error code to a typed error.
    public static func fromBridge(_ code: mtp_error_t, rawError: String) -> TransportError {
        switch code {
        case MTP_OK: return .general(rawError)
        case MTP_ERR_NO_DEVICE: return .noDevice
        case MTP_ERR_OPEN_FAILED: return .openFailed
        case MTP_ERR_NOT_INITIALIZED: return .notInitialized
        case MTP_ERR_STORAGE_NOT_FOUND: return .storageNotFound
        case MTP_ERR_PERMISSION: return .permissionDenied
        case MTP_ERR_CANCELLED: return .cancelled
        case MTP_ERR_NAME_EXISTS: return .nameExists
        case MTP_ERR_GENERAL, MTP_ERR_INVALID_ARGUMENT: return .general(rawError)
        default: return .general(rawError)
        }
    }
}
