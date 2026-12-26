import Foundation
import Testing
@testable import AndroidFileTransferRevampedCore

struct ProgressGateTests {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(UInt64, UInt64)] = []
        func record(_ sent: UInt64, _ total: UInt64) {
            lock.lock(); values.append((sent, total)); lock.unlock()
        }
        var snapshot: [(UInt64, UInt64)] {
            lock.lock(); defer { lock.unlock() }
            return values
        }
    }

    @Test func firstValueForwardsImmediately() {
        let recorder = Recorder()
        let gate = ProgressGate(interval: 60) { recorder.record($0, $1) }
        gate.send(10, 100)
        #expect(recorder.snapshot.count == 1)
        #expect(recorder.snapshot.first?.0 == 10)
        #expect(recorder.snapshot.first?.1 == 100)
    }

    @Test func burstIsCoalescedAndFlushForwardsLatest() {
        let recorder = Recorder()
        let gate = ProgressGate(interval: 60) { recorder.record($0, $1) }
        gate.send(10, 100)
        gate.send(20, 100)
        gate.send(30, 100)
        #expect(recorder.snapshot.count == 1)
        gate.flush()
        #expect(recorder.snapshot.count == 2)
        #expect(recorder.snapshot.last?.0 == 30)
    }

    @Test func flushWithoutPendingValueIsNoOp() {
        let recorder = Recorder()
        let gate = ProgressGate(interval: 60) { recorder.record($0, $1) }
        gate.send(10, 100)
        gate.flush()
        #expect(recorder.snapshot.count == 1)
    }

    @Test func valuesAfterIntervalForwardAgain() async throws {
        let recorder = Recorder()
        let gate = ProgressGate(interval: 0.01) { recorder.record($0, $1) }
        gate.send(10, 100)
        try await Task.sleep(for: .milliseconds(30))
        gate.send(20, 100)
        #expect(recorder.snapshot.count == 2)
        #expect(recorder.snapshot.last?.0 == 20)
    }
}
