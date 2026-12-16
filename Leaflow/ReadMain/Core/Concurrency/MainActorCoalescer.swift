import Foundation

/// Single-slot thread-safe coalescer bridging high-frequency background event streams onto `@MainActor`.
///
/// Guarantees:
/// - At most ONE in-flight `@MainActor` flush task per coalescer (eliminates MainActor `Task` storms).
/// - Payloads arriving within `minInterval` are merged in memory via `merge(existing, incoming)` (default: keep latest).
/// - `reset()` bumps the generation token, discards buffered payloads, and cancels any pending wait so stale frames never land.
/// - `submit(_:immediate: true)` bypasses the throttle window (e.g. for `isFinal` frames).
nonisolated final class MainActorCoalescer<Payload: Sendable>: @unchecked Sendable {
    private struct State {
        var generation: UInt64 = 0
        var activeTaskId: UInt64 = 0
        var pending: Payload?
        var immediateRequested = false
        var scheduled = false
        var waitTask: Task<Void, Never>?
        var lastApply: RuntimeClock.Instant?
    }

    private let minInterval: RuntimeDuration
    private let merge: @Sendable (Payload, Payload) -> Payload
    private let apply: @MainActor (Payload) -> Void
    private let state = LockedState(State())

    init(
        minInterval: RuntimeDuration = .milliseconds(120),
        merge: @escaping @Sendable (Payload, Payload) -> Payload = { _, latest in latest },
        apply: @escaping @MainActor (Payload) -> Void
    ) {
        self.minInterval = minInterval
        self.merge = merge
        self.apply = apply
    }

    deinit {
        let task = state.withValue { s -> Task<Void, Never>? in
            s.generation &+= 1
            s.pending = nil
            s.scheduled = false
            let t = s.waitTask
            s.waitTask = nil
            return t
        }
        task?.cancel()
    }

    /// Submits a payload from any thread or isolation domain.
    func submit(_ payload: Payload, immediate: Bool = false) {
        let action = state.withValue { s -> (gen: UInt64, taskId: UInt64, delay: RuntimeDuration, cancelTask: Task<Void, Never>?)? in
            if let existing = s.pending {
                s.pending = merge(existing, payload)
            } else {
                s.pending = payload
            }
            if immediate {
                s.immediateRequested = true
                if s.scheduled {
                    let oldTask = s.waitTask
                    s.waitTask = nil
                    s.activeTaskId &+= 1
                    return (s.generation, s.activeTaskId, .zero, oldTask)
                }
            }
            guard !s.scheduled else { return nil }
            s.scheduled = true
            s.activeTaskId &+= 1
            let delay: RuntimeDuration
            if s.immediateRequested || minInterval <= .zero {
                delay = .zero
            } else if let last = s.lastApply {
                let elapsed = last.duration(to: .now)
                delay = elapsed < minInterval ? (minInterval - elapsed) : .zero
            } else {
                delay = .zero
            }
            return (s.generation, s.activeTaskId, delay, nil)
        }

        guard let action else { return }
        action.cancelTask?.cancel()
        scheduleFlush(generation: action.gen, taskId: action.taskId, delay: action.delay)
    }

    /// Discards any pending payload and invalidates in-flight flushes from prior sessions.
    func reset() {
        let oldTask = state.withValue { s -> Task<Void, Never>? in
            s.generation &+= 1
            s.activeTaskId &+= 1
            s.pending = nil
            s.immediateRequested = false
            s.scheduled = false
            s.lastApply = nil
            let t = s.waitTask
            s.waitTask = nil
            return t
        }
        oldTask?.cancel()
    }

    /// Immediately applies any buffered payload on `@MainActor` (e.g. before synchronous pause/teardown).
    @MainActor
    func flushNowOnMainActor() {
        let (payload, oldTask) = state.withValue { s -> (Payload?, Task<Void, Never>?) in
            let p = s.pending
            s.pending = nil
            s.immediateRequested = false
            s.scheduled = false
            s.activeTaskId &+= 1
            if p != nil { s.lastApply = .now }
            let t = s.waitTask
            s.waitTask = nil
            return (p, t)
        }
        oldTask?.cancel()
        if let payload {
            apply(payload)
        }
    }

    private func scheduleFlush(generation: UInt64, taskId: UInt64, delay: RuntimeDuration) {
        let task = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await RuntimeSleep.sleep(for: delay)
                if Task.isCancelled { return }
            }
            guard let self else { return }
            self.drainOnMainActor(expectedGeneration: generation, expectedTaskId: taskId)
        }
        let shouldCancel = state.withValue { s -> Bool in
            guard s.generation == generation && s.activeTaskId == taskId && s.scheduled else { return true }
            s.waitTask = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    @MainActor
    private func drainOnMainActor(expectedGeneration: UInt64, expectedTaskId: UInt64) {
        let payload = state.withValue { s -> Payload? in
            guard s.generation == expectedGeneration && s.activeTaskId == expectedTaskId else { return nil }
            s.waitTask = nil
            let next = s.pending
            s.pending = nil
            s.immediateRequested = false
            if next != nil {
                s.lastApply = .now
            } else {
                s.scheduled = false
            }
            return next
        }
        if let payload {
            apply(payload)
        }
        let nextSchedule = state.withValue { s -> (gen: UInt64, taskId: UInt64, delay: RuntimeDuration)? in
            guard s.generation == expectedGeneration && s.activeTaskId == expectedTaskId else { return nil }
            guard s.pending != nil else {
                s.scheduled = false
                return nil
            }
            s.activeTaskId &+= 1
            let delay: RuntimeDuration = (s.immediateRequested || minInterval <= .zero) ? .zero : minInterval
            return (s.generation, s.activeTaskId, delay)
        }
        if let nextSchedule {
            scheduleFlush(generation: nextSchedule.gen, taskId: nextSchedule.taskId, delay: nextSchedule.delay)
        }
    }
}
