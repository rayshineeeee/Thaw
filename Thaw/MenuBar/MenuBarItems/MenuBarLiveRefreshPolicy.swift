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
        now: ContinuousClock.Instant
    ) -> ContinuousClock.Instant {
        let floor = MenuBarItemImageCache.minIconRefreshInterval
        if deferredHidden {
            // At 1 fps the two offscreen deadlines coincide on every tick.
            // Give Hidden the next available slot before Always Hidden is due again.
            return now + .seconds(floor)
        }

        let interval = Duration.seconds(max(target, floor))
        let alwaysInterval = Duration.seconds(max(target, MenuBarCaptureService.minAlwaysHiddenInterval))
        let visibleDue = visible.map { nextDeadline(capturedAt: $0, interval: interval, now: now) }
        let hiddenDue = hidden.map { nextDeadline(capturedAt: $0, interval: interval, now: now) }
        let alwaysDue = alwaysHidden.map { nextDeadline(capturedAt: $0, interval: alwaysInterval, now: now) }
        return [visibleDue, hiddenDue, alwaysDue].compactMap(\.self).min() ?? now + interval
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
