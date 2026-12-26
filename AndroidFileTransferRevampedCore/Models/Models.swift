import Foundation

/// A detected MTP device. `id` is the USB bus/device pair used to open it.
public struct Device: Identifiable, Hashable, Sendable {
    public var id: String { "\(busLocation):\(devnum)" }
    public let busLocation: UInt32
    public let devnum: UInt8
    public let vendor: String
    public let product: String
    public var displayName: String {
        let name = product.isEmpty ? vendor : product
        return name.isEmpty ? "Android device" : name
    }
}

public struct Storage: Identifiable, Hashable, Sendable {
    public var id: UInt32 { rawID }
    public let rawID: UInt32
    public let label: String
    public let totalBytes: UInt64
    public let freeBytes: UInt64

    public init(rawID: UInt32, label: String, totalBytes: UInt64, freeBytes: UInt64) {
        self.rawID = rawID
        self.label = label
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }
    public var isRemovable: Bool { label.localizedCaseInsensitiveContains("sd") || label.localizedCaseInsensitiveContains("external") }
}

public struct FileNode: Identifiable, Hashable, Sendable, Codable {
    public var id: UInt32 { itemID }
    public let itemID: UInt32
    public let parentID: UInt32
    public let storageID: UInt32
    public let name: String
    public let isFolder: Bool
    public let size: UInt64
    public let modifiedDate: Date?
    public let filetype: Int

    public var iconName: String {
        if isFolder { return "folder" }
        switch name.lowercased().split(separator: ".").last ?? "" {
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "bmp", "tiff", "webp": return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv", "webm": return "video"
        case "mp3", "m4a", "aac", "flac", "wav", "ogg": return "music.note"
        case "pdf": return "doc.richtext"
        case "zip", "tar", "gz", "7z": return "archivebox"
        case "txt", "md", "log": return "doc.plaintext"
        default: return "doc"
        }
    }
}

public enum TransferState: Equatable, Sendable {
    case inProgress
    case completed
    case cancelled
    case failed(String)
}

public struct Transfer: Identifiable, Sendable {
    public let id = UUID()
    public let sourceName: String
    public let destinationLabel: String
    public var bytesTransferred: UInt64 = 0
    public var totalBytes: UInt64 = 0
    public var state: TransferState = .inProgress
    public var startedAt: Date = Date()

    public init(sourceName: String, destinationLabel: String) {
        self.sourceName = sourceName
        self.destinationLabel = destinationLabel
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(bytesTransferred) / Double(totalBytes))
    }
    public var rateBytesPerSecond: Double {
        let elapsed = Date().timeIntervalSince(startedAt)
        guard elapsed > 0.2 else { return 0 }
        return Double(bytesTransferred) / elapsed
    }
    public var remainingText: String {
        guard state == .inProgress, rateBytesPerSecond > 0, totalBytes > bytesTransferred else { return "" }
        let seconds = Double(totalBytes - bytesTransferred) / rateBytesPerSecond
        guard seconds.isFinite, seconds / 3600 < Double(Int.max) else { return "" }
        switch seconds {
        case ..<5: return "Less than 5 seconds remaining"
        case ..<15: return "Less than 15 seconds remaining"
        case ..<30: return "Less than 30 seconds remaining"
        case ..<90: return "About 1 minute remaining"
        case ..<3600: return "About \(Int(seconds / 60)) minutes remaining"
        case ..<7200: return "About 1 hour remaining"
        default: return "About \(Int(seconds / 3600)) hours remaining"
        }
    }
}

/// User-facing diagnostic: cause + next step, never a raw libmtp string.
public struct Diagnostic: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let explanation: String
    public let suggestedAction: String
    public var canRetry: Bool = true

    public static func noDevice() -> Diagnostic {
        Diagnostic(title: "No Android device found",
                   explanation: "Please connect your Android device with a USB cable to get started.",
                   suggestedAction: "Check the cable, unlock the phone, and set USB to File Transfer (MTP).")
    }
    public static func notInitialized() -> Diagnostic {
        Diagnostic(title: "The device is not initialised",
                   explanation: "Unlock your phone and select USB File Transfer (MTP).",
                   suggestedAction: "Close apps using the device, such as Google Drive. If it’s the original Android File Transfer app, disable or uninstall it. Reconnect USB or toggle File Transfer off and on, then retry.")
    }
    public static func connectionLost() -> Diagnostic {
        Diagnostic(title: "Connection lost",
                   explanation: "The device disconnected, the cable or port faulted, or the device went to sleep.",
                   suggestedAction: "Reconnect the cable and try again.")
    }
    public static func storageNotFound() -> Diagnostic {
        Diagnostic(title: "Could not find the selected storage",
                   explanation: "The device may be locked, or its storage may be unavailable or removed.",
                   suggestedAction: "Unlock the device, confirm File Transfer (MTP) mode, and retry.")
    }
    public static func permissionDenied() -> Diagnostic {
        Diagnostic(title: "Access denied",
                   explanation: "Make sure your device is unlocked and \"File Transfer\" or \"MTP\" mode is selected.",
                   suggestedAction: "Unlock the device and confirm MTP mode.")
    }
    public static func generic(_ detail: String = "") -> Diagnostic {
        Diagnostic(title: "Something went wrong",
                   explanation: detail.isEmpty ? "Try reconnecting or restarting your device." : detail,
                   suggestedAction: "Reconnect the cable or restart your device.")
    }
}
