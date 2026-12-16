import Foundation

/// Narrow synchronization box for shared mutable state that still needs a synchronous API.
nonisolated final class LockedState<Value: Sendable>: Sendable {
    private let storage: UncheckedLockedState<Value>

    init(_ value: Value) {
        storage = UncheckedLockedState(value)
    }

    var value: Value {
        get {
            storage.value
        }
        set {
            storage.value = newValue
        }
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try storage.withValue { storage in
            try body(&storage)
        }
    }
}

/// Platform synchronization box for values that the Swift type system cannot prove Sendable
/// (JavaScriptCore, CloudKit, WebKit, AVFoundation, UIKit, Foundation observers, etc.).
/// SAFETY: all access to `storage` is serialized by the private lock; callers never receive
/// a mutable reference outside `withValue`.
nonisolated final class UncheckedLockedState<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    var value: Value {
        get {
            lock.withRuntimeLock { storage }
        }
        set {
            lock.withRuntimeLock { storage = newValue }
        }
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withRuntimeLock {
            try body(&storage)
        }
    }
}

nonisolated final class _SendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
