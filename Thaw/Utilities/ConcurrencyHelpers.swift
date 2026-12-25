//
//  ConcurrencyHelpers.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AsyncAlgorithms
import Foundation
import Observation

// MARK: - Debounced Notification Task

/// Runs action once after a burst of notifications settles.
///
/// The observer is registered before this returns and removed when the task
/// ends. Cancel the previous task before a repeated setup, or the old observer
/// keeps yielding into its own stream.
@MainActor
func debouncedNotificationTask(
    center: NotificationCenter,
    name: Notification.Name,
    interval: Duration,
    action: @escaping @MainActor () async -> Void
) -> Task<Void, Never> {
    // Only the newest signal matters. A separate task per send would stay
    // suspended if the consumer were cancelled before receiving it.
    let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observer = center.addObserver(
        forName: name,
        object: nil,
        queue: .main
    ) { _ in continuation.yield(()) }
    return Task { @MainActor in
        defer {
            center.removeObserver(observer)
            continuation.finish()
        }
        for await _ in events.debounce(for: interval) {
            await action()
        }
    }
}

// MARK: - Observed Values

/// A one-shot registration stays on its sources until one of them changes.
/// Include the stream's lifetime so ending the stream removes the registration
/// even when the observed settings never change again.
@MainActor
@Observable
private final class ObservationLifetime {
    var isFinished = false
}

/// Yields the current value, then the newest value after each burst of changes.
@MainActor
func observedValues<Value: Sendable>(
    _ value: @escaping @MainActor () -> Value
) -> AsyncStream<Value> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let lifetime = ObservationLifetime()
        continuation.onTermination = { _ in
            Task { @MainActor in lifetime.isFinished = true }
        }
        trackObservedValue(value, into: continuation, lifetime: lifetime)
    }
}

@MainActor
private func trackObservedValue<Value: Sendable>(
    _ value: @escaping @MainActor () -> Value,
    into continuation: AsyncStream<Value>.Continuation,
    lifetime: ObservationLifetime
) {
    guard !lifetime.isFinished else { return }
    let newValue = withObservationTracking {
        _ = lifetime.isFinished
        return value()
    } onChange: {
        // onChange runs before the setter commits. Read again on the next turn.
        Task { @MainActor in
            trackObservedValue(value, into: continuation, lifetime: lifetime)
        }
    }
    continuation.yield(newValue)
}

// MARK: - Task Timeout

/// An error that indicates that a task timed out.
struct TaskTimeoutError: CustomStringConvertible, LocalizedError {
    let description = "Task timed out before completion"
    var errorDescription: String? {
        description
    }
}

nonisolated extension Task {
    static func withTimeout<C: Clock>(
        _ timeout: C.Instant.Duration,
        tolerance: C.Instant.Duration? = nil,
        clock: C = .continuous,
        operation: @escaping @Sendable () async throws -> Success
    ) async throws -> Success {
        try await withThrowingTaskGroup(of: Success.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await _Concurrency.Task.sleep(for: timeout, tolerance: tolerance, clock: clock)
                throw TaskTimeoutError()
            }
            guard let success = try await group.next() else {
                throw _Concurrency.CancellationError()
            }
            group.cancelAll()
            return success
        }
    }
}

nonisolated extension Task where Failure == any Error {
    /// Runs the given throwing operation asynchronously as part of a
    /// new _unstructured_ top-level task.
    ///
    /// If the operation does not complete within the provided duration,
    /// the task is cancelled and a TaskTimeoutError is thrown.
    ///
    /// timeout: The duration the operation must complete within.
    /// tolerance: The precision threshold of the timeout operation.
    /// clock: The clock that manages the timeout operation.
    /// name: Human readable name of the task.
    /// priority: The priority of the operation.
    /// operation: The operation to perform.
    @discardableResult
    init<C: Clock>(
        timeout: C.Instant.Duration,
        tolerance: C.Instant.Duration? = nil,
        clock: C = .continuous,
        name: String? = nil,
        priority: TaskPriority? = nil,
        @_inheritActorContext @_implicitSelfCapture
        operation: @escaping @Sendable () async throws -> Success
    ) {
        self.init(name: name, priority: priority) {
            try await Task.withTimeout(timeout, tolerance: tolerance, clock: clock, operation: operation)
        }
    }

    /// Runs the given throwing operation asynchronously as part of a
    /// new _unstructured_ _detached_ top-level task.
    ///
    /// If the operation does not complete within the provided duration,
    /// the task is cancelled and a TaskTimeoutError is thrown.
    ///
    /// timeout: The duration the operation must complete within.
    /// tolerance: The precision threshold of the timeout operation.
    /// clock: The clock that manages the timeout operation.
    /// name: Human readable name of the task.
    /// priority: The priority of the operation.
    /// operation: The operation to perform.
    ///
    /// Returns a reference to the task.
    @discardableResult
    static func detached<C: Clock>(
        timeout: C.Instant.Duration,
        tolerance: C.Instant.Duration? = nil,
        clock: C = .continuous,
        name: String? = nil,
        priority: TaskPriority? = nil,
        operation: @escaping @Sendable () async throws -> Success
    ) -> Task<Success, Failure> {
        detached(name: name, priority: priority) {
            try await withTimeout(timeout, tolerance: tolerance, clock: clock, operation: operation)
        }
    }
}
