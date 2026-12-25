import Foundation
import PlatformServices
import XCTest

final class ChatListHighlightClockStepTests: XCTestCase {
    func testPrintTheStepsOfBothClocks() {
        for (name, clock) in [("systemUptime", { ProcessInfo.processInfo.systemUptime }), ("PlatformClock", { PlatformClock.now })] as [(String, () -> Double)] {
            let end = PlatformClock.now + 1
            var last = clock(), steps: [Double] = []
            while PlatformClock.now < end {
                let next = clock()
                if next > last { steps.append((next - last) * 1000) }
                last = next
            }
            steps.sort()
            print("CLOCKSTEP \(name): \(steps.count) steps in 1 s, median \(steps.isEmpty ? 0 : steps[steps.count / 2]) ms, longest \(steps.last ?? 0) ms")
        }
    }
}
