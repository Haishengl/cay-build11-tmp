import os

/// Narrow synchronization box for shared mutable state that still needs a synchronous API.
nonisolated final class LockedState<Value: Sendable>: Sendable {
    private let storage: OSAllocatedUnfairLock<Value>

    init(_ value: Value) {
        storage = OSAllocatedUnfairLock(initialState: value)
    }

    var value: Value {
        get {
            storage.withLockUnchecked { $0 }
        }
        set {
            storage.withLockUnchecked { $0 = newValue }
        }
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try storage.withLockUnchecked { storage in
            try body(&storage)
        }
    }
}

/// Platform synchronization box for values that the Swift type system cannot prove Sendable
/// (JavaScriptCore, CloudKit, WebKit, AVFoundation, UIKit, Foundation observers, etc.).
/// SAFETY: all access to `storage` is serialized by the private lock; callers never receive
/// a mutable reference outside `withValue`.
nonisolated final class UncheckedLockedState<Value>: @unchecked Sendable {
    private let storage: OSAllocatedUnfairLock<Value>

    init(_ value: Value) {
        storage = OSAllocatedUnfairLock(uncheckedState: value)
    }

    var value: Value {
        get {
            storage.withLockUnchecked { $0 }
        }
        set {
            storage.withLockUnchecked { $0 = newValue }
        }
    }

    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try storage.withLockUnchecked { storage in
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
