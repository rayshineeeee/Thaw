//
//  MenuBarLiveRefreshPolicyTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@Suite("Menu bar live refresh policy")
struct MenuBarLiveRefreshPolicyTests {
    @Test("The live loop needs demand, a nonzero interval and recording permission")
    func loopGating() {
        for visible in [true, false] {
            for attention in [true, false] {
                func runs(_ interval: Double, permitted: Bool) -> Bool {
                    MenuBarLiveRefreshPolicy.shouldRun(
                        interval: interval,
                        hasPermission: permitted,
                        hasVisibleConsumer: visible,
                        hasAttentionDemand: attention
                    )
                }
                #expect(!runs(0, permitted: true))
                #expect(!runs(1, permitted: false))
                #expect(runs(1, permitted: true) == (visible || attention))
            }
        }
    }

    @Test("Off disables every section")
    func offDisablesAllSections() {
        for section in MenuBarSection.Name.allCases {
            #expect(MenuBarLiveRefreshPolicy.refreshInterval(for: section, target: 0) == nil)
        }
    }

    @Test("Hidden and visible follow the target interval")
    func hiddenAndVisibleFollowTarget() {
        let target = 1.0 / 30.0
        #expect(MenuBarLiveRefreshPolicy.refreshInterval(for: .visible, target: target) == target)
        #expect(MenuBarLiveRefreshPolicy.refreshInterval(for: .hidden, target: target) == target)
        #expect(
            MenuBarLiveRefreshPolicy.refreshInterval(for: .alwaysHidden, target: target)
                == MenuBarCaptureService.minAlwaysHiddenInterval
        )
    }

    @Test("Always Hidden never goes faster than 1 fps")
    func alwaysHiddenCeiling() {
        #expect(MenuBarLiveRefreshPolicy.refreshInterval(for: .alwaysHidden, target: 0.2) == 1)
        #expect(MenuBarLiveRefreshPolicy.refreshInterval(for: .alwaysHidden, target: 2) == 2)
    }

    @Test("The first frame is due immediately")
    func firstFrameIsDue() {
        let now = ContinuousClock.now
        #expect(
            MenuBarLiveRefreshPolicy.isDue(
                lastCaptureAt: nil,
                now: now,
                interval: .milliseconds(33)
            )
        )
        #expect(
            !MenuBarLiveRefreshPolicy.isDue(
                lastCaptureAt: now,
                now: now,
                interval: .seconds(1)
            )
        )
        #expect(
            MenuBarLiveRefreshPolicy.isDue(
                lastCaptureAt: now,
                now: now + .seconds(1),
                interval: .seconds(1)
            )
        )
    }

    @Test("An overrun drops missed frames instead of queuing")
    func overrunDropsMissedFrames() {
        let capturedAt = ContinuousClock.now
        let now = capturedAt + .milliseconds(80)
        let deadline = MenuBarLiveRefreshPolicy.nextDeadline(
            capturedAt: capturedAt,
            interval: .milliseconds(33),
            now: now
        )
        #expect(deadline == now + .milliseconds(33))
    }

    @Test("When both are due, Always Hidden goes first so Hidden cannot starve it")
    func alwaysHiddenNotStarvedWhenBothDue() {
        #expect(
            MenuBarLiveRefreshPolicy.nextOffscreenSection(hiddenDue: true, alwaysHiddenDue: true)
                == .alwaysHidden
        )
        #expect(
            MenuBarLiveRefreshPolicy.nextOffscreenSection(hiddenDue: true, alwaysHiddenDue: false)
                == .hidden
        )
        #expect(
            MenuBarLiveRefreshPolicy.nextOffscreenSection(hiddenDue: false, alwaysHiddenDue: true)
                == .alwaysHidden
        )
        #expect(
            MenuBarLiveRefreshPolicy.nextOffscreenSection(hiddenDue: false, alwaysHiddenDue: false)
                == nil
        )
    }

    @Test("Sustained Hidden due-ticks still serve Always Hidden once per cycle")
    func sustainedHiddenStillServesAlwaysHidden() {
        var hiddenCaptures = 0
        var alwaysCaptures = 0
        var alwaysHiddenDue = true
        for _ in 0 ..< 30 {
            switch MenuBarLiveRefreshPolicy.nextOffscreenSection(
                hiddenDue: true,
                alwaysHiddenDue: alwaysHiddenDue
            ) {
            case .alwaysHidden:
                alwaysCaptures += 1
                alwaysHiddenDue = false
            case .hidden:
                hiddenCaptures += 1
            case .visible, nil:
                break
            }
        }
        #expect(alwaysCaptures == 1)
        #expect(hiddenCaptures == 29)
    }

    @Test("A failing section slows independently and recovers on the first good frame")
    func failedCaptureCadence() {
        var retries = MenuBarLiveRefreshPolicy.RetryDelays()
        let start = ContinuousClock.now
        var attempt = start
        var attempts = 0
        while attempt < start + .seconds(4), attempts < 17 {
            attempts += 1
            retries.record(.visible, captured: false)
            attempt = MenuBarLiveRefreshPolicy.nextWake(
                visible: attempt, hidden: nil, alwaysHidden: nil, deferredHidden: false,
                target: 0.25, now: attempt, retries: retries
            )
        }
        #expect(attempts == 4)
        #expect(retries.interval(for: .visible, target: 0.25) == .seconds(2))
        #expect(retries.interval(for: .visible, target: 3) == .seconds(3))
        #expect(retries.interval(for: .hidden, target: 0.25) == .milliseconds(250))
        #expect(retries.interval(for: .alwaysHidden, target: 0.25) == .seconds(1))
        let next = MenuBarLiveRefreshPolicy.nextWake(
            visible: start, hidden: start, alwaysHidden: nil, deferredHidden: false,
            target: 0.25, now: start, retries: retries
        )
        #expect(next == start + .milliseconds(250))
        retries.record(.visible, captured: true)
        #expect(retries.interval(for: .visible, target: 0.25) == .milliseconds(250))
    }

    @Test("A slow section cannot trigger an immediate catch-up tick")
    func loopDeadlineHonorsOverrun() {
        let start = ContinuousClock.now
        let end = start + .milliseconds(80)
        let interval = MenuBarItemImageCache.minIconRefreshInterval
        let wake = MenuBarLiveRefreshPolicy.nextWake(
            visible: start, hidden: start, alwaysHidden: nil, deferredHidden: false,
            target: interval, now: end
        )
        #expect(wake == end + .seconds(interval))
    }

    @Test("An Always Hidden trigger alone does not poll at the visible frame rate")
    func loneAlwaysHiddenDemandSleepsUntilItsDeadline() {
        let start = ContinuousClock.now
        let wake = MenuBarLiveRefreshPolicy.nextWake(
            visible: nil, hidden: nil, alwaysHidden: start, deferredHidden: false,
            target: MenuBarItemImageCache.minIconRefreshInterval, now: start + .milliseconds(5)
        )
        #expect(wake == start + .seconds(1))
    }

    @Test("Both offscreen sections refresh at 1 fps without starving Hidden")
    func coincidentDeadlinesServeBothSections() {
        let start = ContinuousClock.now
        var now = start
        var hidden: ContinuousClock.Instant?
        var always: ContinuousClock.Instant?
        var deferred = false

        for tick in 0 ..< 20 {
            let hiddenDue = MenuBarLiveRefreshPolicy.isDue(lastCaptureAt: hidden, now: now, interval: .seconds(1))
            let alwaysDue = MenuBarLiveRefreshPolicy.isDue(lastCaptureAt: always, now: now, interval: .seconds(1))
            let selected = MenuBarLiveRefreshPolicy.nextOffscreenSection(
                hiddenDue: hiddenDue, alwaysHiddenDue: alwaysDue, deferredHidden: deferred
            )
            #expect(selected == (tick.isMultiple(of: 2) ? .alwaysHidden : .hidden))
            deferred = hiddenDue && selected == .alwaysHidden
            if selected == .hidden {
                hidden = now
            } else {
                always = now
            }
            now = MenuBarLiveRefreshPolicy.nextWake(
                visible: nil, hidden: hidden, alwaysHidden: always, deferredHidden: deferred,
                target: 1, now: now + .milliseconds(5)
            )
        }
        #expect(now == start + .seconds(10))
    }

    @Test("Hidden keeps its deferred turn when the first capture overruns both intervals")
    func deferredHiddenSurvivesOverrun() {
        #expect(
            MenuBarLiveRefreshPolicy.nextOffscreenSection(
                hiddenDue: true, alwaysHiddenDue: true, deferredHidden: true
            ) == .hidden
        )
    }

    @Test("A fast capture waits out the remainder of the interval")
    func fastCaptureSubtractsCaptureTime() {
        let capturedAt = ContinuousClock.now
        let now = capturedAt + .milliseconds(10)
        let deadline = MenuBarLiveRefreshPolicy.nextDeadline(
            capturedAt: capturedAt,
            interval: .milliseconds(33),
            now: now
        )
        #expect(deadline == capturedAt + .milliseconds(33))
    }
}
