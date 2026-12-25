import Dispatch
import Foundation

func precise() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

let start = precise()
var uptimes: [Double] = [], clocks: [Double] = []
for frame in 0 ..< 144 {
    while precise() - start < Double(frame) / 144 {}
    uptimes.append(ProcessInfo.processInfo.systemUptime)
    clocks.append(precise())
}
func still(_ times: [Double]) -> Int { zip(times, times.dropFirst()).filter { $0 >= $1 }.count }
print("PROBE frames that stand still in one second at 144 Hz: systemUptime \(still(uptimes)), PlatformClock \(still(clocks)), of 143")
print("PROBE systemUptime minus PlatformClock: \(ProcessInfo.processInfo.systemUptime - precise()) s")
print("PROBE TimeZone(identifier: \"Asia/Kathmandu\"): \(TimeZone(identifier: "Asia/Kathmandu").map { String($0.secondsFromGMT()) } ?? "nil")")
