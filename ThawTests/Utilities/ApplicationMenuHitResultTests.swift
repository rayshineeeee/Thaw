//
//  ApplicationMenuHitResultTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing
@testable import Thaw

@Suite("Application menu hit result")
struct ApplicationMenuHitResultTests {
    /// A 1512-point-wide display with a 24-point menu bar.
    private let strip = CGRect(x: 0, y: 0, width: 1512, height: 24)

    /// Apple, Firefox, File, Edit laid out along the menu bar.
    private let onScreenMenus = [
        CGRect(x: 10, y: 0, width: 30, height: 24),
        CGRect(x: 40, y: 0, width: 60, height: 24),
        CGRect(x: 100, y: 0, width: 40, height: 24),
        CGRect(x: 140, y: 0, width: 40, height: 24),
    ]

    @Test("A click on a menu title is inside the application menu")
    func hitOnMenuTitle() {
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: onScreenMenus,
            mouseLocation: CGPoint(x: 120, y: 12),
            menuBarStrip: strip
        ) == true)
    }

    @Test("A click past the last menu is not inside the application menu")
    func missPastLastMenu() {
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: onScreenMenus,
            mouseLocation: CGPoint(x: 800, y: 12),
            menuBarStrip: strip
        ) == false)
    }

    @Test("Menu frames outside the menu bar are indeterminate (#1028)")
    func offScreenTreeIsIndeterminate() {
        // A self-built AX tree reporting menus inside the browser window.
        let windowMenus = onScreenMenus.map { $0.offsetBy(dx: 0, dy: 300) }
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: windowMenus,
            mouseLocation: CGPoint(x: 120, y: 12),
            menuBarStrip: strip
        ) == nil)
    }

    @Test("A menu tree partly outside the menu bar is indeterminate")
    func mixedTreeIsIndeterminate() {
        let mixed = [onScreenMenus[0], onScreenMenus[1].offsetBy(dx: 0, dy: 300)]
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: mixed,
            mouseLocation: CGPoint(x: 120, y: 12),
            menuBarStrip: strip
        ) == nil)
    }

    @Test("An empty menu tree is indeterminate")
    func emptyTreeIsIndeterminate() {
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: [],
            mouseLocation: CGPoint(x: 120, y: 12),
            menuBarStrip: strip
        ) == nil)
    }

    @Test("Without a known menu bar strip a miss stays a miss")
    func unknownStripKeepsMiss() {
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: [],
            mouseLocation: CGPoint(x: 120, y: 12),
            menuBarStrip: nil
        ) == false)
    }

    @Test("Menus on a secondary display are judged against that display's strip")
    func secondaryDisplayStrip() {
        let secondStrip = strip.offsetBy(dx: 1512, dy: 0)
        let secondMenus = onScreenMenus.map { $0.offsetBy(dx: 1512, dy: 0) }
        #expect(HIDEventManager.applicationMenuHitResult(
            childFrames: secondMenus,
            mouseLocation: CGPoint(x: 1512 + 800, y: 12),
            menuBarStrip: secondStrip
        ) == false)
    }
}

@Suite("Menu bar input filters")
struct MenuBarInputFilterTests {
    @Test("Clicks outside the menu bar or inside the notch avoid Window Server queries")
    func geometryBeforeVisibility() {
        var notchChecks = 0
        var visibilityChecks = 0
        func inNotch() -> Bool {
            notchChecks += 1
            return true
        }
        func visible() -> Bool {
            visibilityChecks += 1
            return true
        }

        for inMenuBar in [false, true] {
            let hit = HIDEventManager.shouldHitTestEmptySpace(
                inMenuBar: inMenuBar,
                inNotch: inNotch(),
                requireVisibleItems: true,
                hasVisibleItems: visible()
            )
            #expect(!hit)
        }
        #expect(notchChecks == 1)
        #expect(visibilityChecks == 0)
    }

    @Test("Only clicks require visible items when the pointer is in the menu bar")
    func fullscreenMenuVisibility() {
        var visibilityChecks = 0
        func visible(_ value: Bool) -> Bool {
            visibilityChecks += 1
            return value
        }

        for requireVisible in [true, false] {
            for isVisible in [true, false] {
                let hit = HIDEventManager.shouldHitTestEmptySpace(
                    inMenuBar: true,
                    inNotch: false,
                    requireVisibleItems: requireVisible,
                    hasVisibleItems: visible(isVisible)
                )
                #expect(hit == (!requireVisible || isVisible))
            }
        }
        #expect(visibilityChecks == 2)
    }

    @Test("Scroll actions preserve the signed average and strict thresholds")
    func scrollThresholds() {
        #expect(HIDEventManager.scrollAction(deltaX: 7, deltaY: 3) == nil)
        #expect(HIDEventManager.scrollAction(deltaX: -10, deltaY: 0) == nil)
        #expect(HIDEventManager.scrollAction(deltaX: -20, deltaY: 20) == nil)
        #expect(HIDEventManager.scrollAction(deltaX: 0, deltaY: 10.1) == .show)
        #expect(HIDEventManager.scrollAction(deltaX: -6, deltaY: -5) == .hide)
    }
}
