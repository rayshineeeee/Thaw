//
//  AdaptiveCaptureRefreshTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// Covers what an appearance configuration asks the menu bar manager to sample,
/// and what a change to it does to the running adaptive refresh.
///
/// .adaptive and .adaptiveGradient are both adaptive, but only the
/// gradient renders from a palette. Treating them as one state leaves the bar
/// on its average-color fallback until an unrelated poll fires.
@MainActor
@Suite("Adaptive capture refresh")
struct AdaptiveCaptureRefreshTests {
    private func requirements(
        tintKind: MenuBarTintKind = .noTint,
        backgroundKind: MenuBarBackgroundKind = .none,
        tintOpacity: Double = 0.2,
        shape: MenuBarShapeKind = .full
    ) -> MenuBarManager.AdaptiveCaptureRequirements {
        var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
        configuration.shapeKind = shape
        configuration.staticConfiguration.tintKind = tintKind
        configuration.staticConfiguration.backgroundKind = backgroundKind
        configuration.staticConfiguration.tintOpacity = tintOpacity
        return MenuBarManager.AdaptiveCaptureRequirements(configuration: configuration)
    }

    // MARK: - Requirements

    @Test("A static appearance samples nothing")
    func staticAppearanceSamplesNothing() {
        let staticAppearance = requirements(tintKind: .solid, backgroundKind: .gradient)

        #expect(!staticAppearance.needsAverageColor)
        #expect(!staticAppearance.needsPalette)
        #expect(!staticAppearance.isAdaptive)
    }

    @Test("An adaptive tint or background needs the average color alone")
    func adaptiveKindsNeedTheAverageColor() {
        let adaptiveTint = requirements(tintKind: .adaptive)
        let adaptiveBackground = requirements(backgroundKind: .adaptive)

        for adaptive in [adaptiveTint, adaptiveBackground] {
            #expect(adaptive.needsAverageColor)
            #expect(!adaptive.needsPalette)
            #expect(adaptive.isAdaptive)
        }
    }

    @Test("The adaptive gradient needs a palette on top of the average color")
    func adaptiveGradientNeedsAPalette() {
        let gradient = requirements(tintKind: .adaptiveGradient)

        #expect(gradient.needsAverageColor)
        #expect(gradient.needsPalette)
        #expect(gradient.isAdaptive)
    }

    // MARK: - Refresh Transitions

    @Test("Removing and restoring the shape stops and restarts its saved adaptive tint")
    func shapeChangesAloneControlCapture() {
        for tint in [MenuBarTintKind.adaptive, .adaptiveGradient] {
            let hidden = requirements(tintKind: tint, shape: .noShape)
            #expect(!hidden.needsAverageColor)
            #expect(!hidden.needsPalette)
            for shape in [MenuBarShapeKind.full, .split, .notch] {
                let visible = requirements(tintKind: tint, shape: shape)
                #expect(MenuBarManager.adaptiveRefreshAction(from: visible, to: hidden) == .stop)
                #expect(MenuBarManager.adaptiveRefreshAction(from: hidden, to: visible) == .start)
            }
        }
    }

    @Test("An adaptive background without a shape keeps only the menu bar strip")
    func hiddenGradientPreservesAdaptiveBackground() {
        let visible = requirements(tintKind: .adaptiveGradient, backgroundKind: .adaptive)
        let hidden = requirements(tintKind: .adaptiveGradient, backgroundKind: .adaptive, shape: .noShape)
        #expect(hidden.needsAverageColor)
        #expect(!hidden.needsPalette)
        #expect(MenuBarManager.adaptiveRefreshAction(from: visible, to: hidden) == .recapture)
        #expect(MenuBarManager.adaptiveRefreshAction(from: hidden, to: visible) == .recapture)
        #expect(hidden == requirements(backgroundKind: .adaptive, shape: .noShape))
    }

    @Test("Switching between the two adaptive tints captures right away")
    func switchingBetweenAdaptiveTintsCaptures() {
        let adaptive = requirements(tintKind: .adaptive)
        let gradient = requirements(tintKind: .adaptiveGradient)

        #expect(MenuBarManager.adaptiveRefreshAction(from: adaptive, to: gradient) == .recapture)
        #expect(MenuBarManager.adaptiveRefreshAction(from: gradient, to: adaptive) == .recapture)
    }

    @Test("An adaptive background gaining the gradient tint captures right away")
    func adaptiveBackgroundGainingTheGradientCaptures() {
        let background = requirements(backgroundKind: .adaptive)
        let backgroundWithGradient = requirements(tintKind: .adaptiveGradient, backgroundKind: .adaptive)

        #expect(
            MenuBarManager.adaptiveRefreshAction(from: background, to: backgroundWithGradient) == .recapture
        )
    }

    @Test("Turning an adaptive kind on starts the refresh")
    func turningAdaptiveOnStartsTheRefresh() {
        let solid = requirements(tintKind: .solid)

        #expect(MenuBarManager.adaptiveRefreshAction(from: solid, to: requirements(tintKind: .adaptive)) == .start)
        #expect(
            MenuBarManager.adaptiveRefreshAction(from: nil, to: requirements(tintKind: .adaptiveGradient)) == .start
        )
    }

    @Test("Turning every adaptive kind off stops the refresh")
    func turningAdaptiveOffStopsTheRefresh() {
        let gradient = requirements(tintKind: .adaptiveGradient)
        let solid = requirements(tintKind: .solid)

        #expect(MenuBarManager.adaptiveRefreshAction(from: gradient, to: solid) == .stop)
        // The first configuration seen is stopped rather than left alone, so a
        // refresh from an earlier observer never outlives it.
        #expect(MenuBarManager.adaptiveRefreshAction(from: nil, to: solid) == .stop)
    }

    @Test("An appearance change that samples the same thing leaves the refresh alone")
    func unrelatedChangeLeavesTheRefreshAlone() {
        let gradient = requirements(tintKind: .adaptiveGradient, tintOpacity: 0.2)
        let fainterGradient = requirements(tintKind: .adaptiveGradient, tintOpacity: 0.6)

        #expect(MenuBarManager.adaptiveRefreshAction(from: gradient, to: fainterGradient) == .unchanged)
    }
}
