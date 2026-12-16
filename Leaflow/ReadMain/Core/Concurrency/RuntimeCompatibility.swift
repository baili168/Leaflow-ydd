import Darwin
import Foundation

/// The small duration surface needed by timers and coalescers, available on iOS 15.
nonisolated struct RuntimeDuration: Sendable, Comparable {
    fileprivate let seconds: Double

    static let zero = RuntimeDuration(seconds: 0)

    static func seconds(_ value: Double) -> Self {
        Self(seconds: value)
    }

    static func milliseconds(_ value: Double) -> Self {
        Self(seconds: value / 1_000)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.seconds < rhs.seconds
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(seconds: lhs.seconds - rhs.seconds)
    }

    fileprivate var sleepNanoseconds: UInt64 {
        guard seconds > 0 else { return 0 }
        let nanoseconds = seconds * 1_000_000_000
        // Saturate before conversion, including positive infinity, to avoid overflow traps.
        guard nanoseconds < Double(UInt64.max) else { return .max }
        return UInt64(nanoseconds.rounded(.up))
    }
}

nonisolated enum RuntimeSleep {
    /// Uses the cancellation-aware concurrency API back-deployed to iOS 15.
    static func sleep(for duration: RuntimeDuration) async throws {
        try await Task<Never, Never>.sleep(nanoseconds: duration.sleepNanoseconds)
    }
}

/// Like ContinuousClock, this clock advances while the device is asleep and ignores wall-clock changes.
nonisolated enum RuntimeClock {
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    nonisolated struct Instant: Sendable {
        private let ticks: UInt64

        static var now: Self { Self(ticks: mach_continuous_time()) }

        func duration(to other: Self) -> RuntimeDuration {
            if other.ticks >= ticks {
                return .seconds(Double(other.ticks - ticks) * RuntimeClock.secondsPerTick)
            }
            return .seconds(-Double(ticks - other.ticks) * RuntimeClock.secondsPerTick)
        }
    }
}

extension NSLocking {
    /// Avoids the newer Foundation withLock convenience API on the iOS 15 path.
    nonisolated func withRuntimeLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock()
        defer { unlock() }
        return try body()
    }
}
