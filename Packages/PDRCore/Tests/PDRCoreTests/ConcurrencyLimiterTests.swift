import Foundation
import Testing
@testable import PDRCore

@Suite("Concurrency Limiter")
struct ConcurrencyLimiterTests {
    private actor Probe {
        private(set) var active = 0
        private(set) var peak = 0
        private(set) var order: [Int] = []

        func enter(_ id: Int) {
            active += 1
            peak = max(peak, active)
            order.append(id)
        }

        func leave() {
            active -= 1
        }
    }

    @Test("Never runs more than the limit at once and starts work in FIFO order")
    func respectsLimitAndOrder() async throws {
        let limiter = ConcurrencyLimiter(limit: 2)
        let probe = Probe()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for id in 0..<6 {
                group.addTask {
                    try await limiter.run {
                        await probe.enter(id)
                        try await Task.sleep(for: .milliseconds(20))
                        await probe.leave()
                    }
                }
                // Stagger submission so arrival order is deterministic.
                try await Task.sleep(for: .milliseconds(2))
            }
            try await group.waitForAll()
        }

        #expect(await probe.peak == 2)
        #expect(await probe.order == Array(0..<6))
    }

    @Test("A waiter cancelled while queued throws and frees nothing it did not hold")
    func cancelledWaiterLeavesQueue() async throws {
        let limiter = ConcurrencyLimiter(limit: 1)
        let probe = Probe()

        let holder = Task {
            try await limiter.run {
                await probe.enter(0)
                try await Task.sleep(for: .milliseconds(80))
                await probe.leave()
            }
        }
        try await Task.sleep(for: .milliseconds(10))

        let waiter = Task {
            try await limiter.run { await probe.enter(1) }
        }
        try await Task.sleep(for: .milliseconds(10))
        waiter.cancel()

        await #expect(throws: CancellationError.self) { try await waiter.value }
        try await holder.value

        // The slot is usable again after the holder finishes.
        try await limiter.run { await probe.enter(2) }
        #expect(await probe.order == [0, 2])
    }
}
