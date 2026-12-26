import Foundation

/// Throttles progress callbacks so a transfer updates the UI at most
/// once per interval, instead of once per USB chunk.
///
/// The transport calls the progress handler from a background actor
/// (the C bridge invokes it synchronously inside `mtp_*` calls).
/// Updating `@Observable` state on every chunk would invalidate the
/// whole view tree dozens of times per second. The gate coalesces
/// bursts and always forwards the final value, so the UI still ends
/// at 100%.
public final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private var lastForwardedAt: Date?
    private var pending: (UInt64, UInt64)?
    private let handler: @Sendable (UInt64, UInt64) -> Void

    public init(interval: TimeInterval = 0.1,
                handler: @escaping @Sendable (UInt64, UInt64) -> Void) {
        self.interval = interval
        self.handler = handler
    }

    /// Forward immediately if the interval has elapsed; otherwise
    /// remember the latest value for `flush()`.
    public func send(_ sent: UInt64, _ total: UInt64) {
        lock.lock()
        let now = Date()
        if let last = lastForwardedAt, now.timeIntervalSince(last) < interval {
            pending = (sent, total)
            lock.unlock()
            return
        }
        lastForwardedAt = now
        pending = nil
        lock.unlock()
        handler(sent, total)
    }

    /// Forward the most recent value if it was coalesced. Call on
    /// completion so the final state is never dropped.
    public func flush() {
        lock.lock()
        guard let value = pending else { lock.unlock(); return }
        pending = nil
        lastForwardedAt = Date()
        lock.unlock()
        handler(value.0, value.1)
    }
}
