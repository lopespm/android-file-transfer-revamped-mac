import Foundation

public enum Formatting {
    /// One shared formatter: `DateFormatter` construction is expensive
    /// and rows call this on every render.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    public static func size(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return unit == 0 ? "\(Int(value)) B" : String(format: "%.1f %@", value, units[unit])
    }

    public static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dateFormatter.string(from: date)
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        bytesPerSecond > 0 && bytesPerSecond < Double(UInt64.max) ? "\(size(UInt64(bytesPerSecond)))/s" : ""
    }
}
