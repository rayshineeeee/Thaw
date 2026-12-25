//
//  MenuBarLiveRefreshPolicy.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Pure live-refresh cadence decisions.
nonisolated enum MenuBarLiveRefreshPolicy {
    static func shouldRun(
        interval: TimeInterval,
        hasPermission: Bool,
        hasVisibleConsumer: Bool,
        hasAttentionDemand: Bool
    ) -> Bool {
        interval > 0 && hasPermission && (hasVisibleConsumer || hasAttentionDemand)
    }

    /// An empty capture can persist for a whole session. Slow down only the
    /// failing section and let its next good frame restore the requested rate.
    struct RetryDelays {
        private var delays: [MenuBarSection.Name: TimeInterval] = [:]

        mutating func record(_ section: MenuBarSection.Name, captured: Bool) {
            if captured {
                delays.removeValue(forKey: section)
            } else {
                delays[section] = min(2, (delays[section] ?? 0.25) * 2)
            }
        }

        func interval(for section: MenuBarSection.Name, target: TimeInterval) -> Duration {
            let base = refreshInterval(for: section, target: target) ?? MenuBarItemImageCache.minIconRefreshInterval
            return .seconds(max(base, delays[section] ?? 0))
        }
    }

    /// Returns the live interval for section, or nil when refresh is Off.
    static func refreshInterval(
        for section: MenuBarSection.Name,
        target: TimeInterval
    ) -> TimeInterval? {
        guard target > 0 else { return nil }
        switch section {
        case .visible, .hidden:
            return max(target, MenuBarItemImageCache.minIconRefreshInterval)
        case .alwaysHidden:
            return max(target, MenuBarCaptureService.minAlwaysHiddenInterval)
        }
    }

    /// One offscreen request in flight. When both are due, Always Hidden goes
    /// first: isDue already caps it at 1 fps, so this cannot raise its rate,
    /// and Hidden retries on the next wake instead of starving it.
    static func nextOffscreenSection(
        hiddenDue: Bool,
        alwaysHiddenDue: Bool,
        deferredHidden: Bool = false
    ) -> MenuBarSection.Name? {
        if deferredHidden, hiddenDue { return .hidden }
        if alwaysHiddenDue { return .alwaysHidden }
        if hiddenDue { return .hidden }
        return nil
    }

    /// First frame is due immediately; later frames wait for interval.
    static func isDue(
        lastCaptureAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant,
        interval: Duration
    ) -> Bool {
        guard let lastCaptureAt else { return true }
        return now - lastCaptureAt >= interval
    }

    /// Evaluate all deadlines after capture has finished. Including an old
    /// tick deadline in the minimum would undo the overrun delay. A section
    /// without demand contributes no deadline.
    static func nextWake(
        visible: ContinuousClock.Instant?,
        hidden: ContinuousClock.Instant?,
        alwaysHidden: ContinuousClock.Instant?,
        deferredHidden: Bool,
        target: TimeInterval,
        now: ContinuousClock.Instant,
        retries: RetryDelays = RetryDelays()
    ) -> ContinuousClock.Instant {
        let floor = MenuBarItemImageCache.minIconRefreshInterval
        if deferredHidden {
            // At 1 fps the two offscreen deadlines coincide on every tick.
            // Give Hidden the next available slot before Always Hidden is due again.
            return now + .seconds(floor)
        }

        func deadline(_ capturedAt: ContinuousClock.Instant?, for section: MenuBarSection.Name) -> ContinuousClock.Instant? {
            capturedAt.map { nextDeadline(capturedAt: $0, interval: retries.interval(for: section, target: target), now: now) }
        }
        return [
            deadline(visible, for: .visible),
            deadline(hidden, for: .hidden),
            deadline(alwaysHidden, for: .alwaysHidden),
        ].compactMap(\.self).min() ?? now + .seconds(max(target, floor))
    }

    /// Drops missed frames: if capture overran interval, wait a full interval
    /// from now instead of queuing catch-up work.
    static func nextDeadline(
        capturedAt: ContinuousClock.Instant,
        interval: Duration,
        now: ContinuousClock.Instant
    ) -> ContinuousClock.Instant {
        let due = capturedAt + interval
        return due > now ? due : now + interval
    }
}
