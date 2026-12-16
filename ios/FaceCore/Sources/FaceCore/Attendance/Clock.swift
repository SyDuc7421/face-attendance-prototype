import Foundation

/// Wall clock plus a monotonic clock that keeps running while the phone sleeps.
/// The server compares the two to spot a changed device time.
public struct DeviceClock: @unchecked Sendable {
    public var now: () -> Double
    public var monotonic: () -> Double
    public var bootID: () -> String

    public init(now: @escaping () -> Double, monotonic: @escaping () -> Double, bootID: @escaping () -> String) {
        (self.now, self.monotonic, self.bootID) = (now, monotonic, bootID)
    }

    public static let system = DeviceClock(
        now: { Date().timeIntervalSince1970 },
        monotonic: {
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            return Double(mach_continuous_time()) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        },
        bootID: {
            var buffer = [CChar](repeating: 0, count: 64)
            var length = buffer.count
            sysctlbyname("kern.bootsessionuuid", &buffer, &length, nil, 0)
            return String(cString: buffer)
        })
}
