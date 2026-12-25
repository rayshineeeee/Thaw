//
//  IceBarColorManager.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import Observation
import SwiftUI

/// Samples the menu bar / wallpaper strip under the Thaw Bar for icon contrast.
///
/// Samples whichever screen the panel is on, not just the main display.
@MainActor
@Observable
final class IceBarColorManager {
    private(set) var colorInfo: MenuBarAverageColorInfo?

    @ObservationIgnored
    private weak var iceBarPanel: IceBarPanel?

    @ObservationIgnored
    private var windowImage: CGImage?

    /// A capture only writes windowImage if this hasn't moved since it
    /// started, so a late completion can't undo a clear or a newer capture.
    @ObservationIgnored
    private var windowImageGeneration: Int = 0

    @ObservationIgnored
    private var cancellables = Set<AnyCancellable>()

    /// Active only while the Thaw Bar is visible.
    @ObservationIgnored
    private var periodicRefreshCancellable: AnyCancellable?

    @ObservationIgnored
    private(set) var lastDisplayID: CGDirectDisplayID?

    func performSetup(with iceBarPanel: IceBarPanel) {
        self.iceBarPanel = iceBarPanel
        configureCancellables()
    }

    private func configureCancellables() {
        stopSampling()
        var c = Set<AnyCancellable>()

        if let iceBarPanel {
            iceBarPanel.publisher(for: \.screen)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak iceBarPanel] screen in
                    guard let screen, let iceBarPanel, iceBarPanel.isVisible, screen.displayID == iceBarPanel.screen?.displayID else { return }
                    self?.startSampling(on: screen)
                }
                .store(in: &c)

            iceBarPanel.publisher(for: \.frame)
                .throttle(for: 0.1, scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self, weak iceBarPanel] frame in
                    guard
                        let self,
                        let iceBarPanel,
                        let screen = iceBarPanel.screen,
                        iceBarPanel.isVisible
                    else {
                        return
                    }
                    withAnimation(.interactiveSpring) {
                        self.updateColorInfo(with: frame, screen: screen)
                    }
                }
                .store(in: &c)

            Publishers.Merge3(
                NSWorkspace.shared.notificationCenter
                    .publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
                    .replace(with: ()),
                NotificationCenter.default
                    .publisher(for: NSApplication.didChangeScreenParametersNotification)
                    .replace(with: ()),
                DistributedNotificationCenter.default()
                    .publisher(for: DistributedNotificationCenter.interfaceThemeChangedNotification)
                    .replace(with: ())
            )
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak iceBarPanel] in
                guard let self else {
                    return
                }
                // Also invalidates any in-flight capture.
                self.clearWindowImage()
                guard
                    let iceBarPanel,
                    iceBarPanel.isVisible,
                    let screen = iceBarPanel.screen
                else {
                    return
                }
                self.sampleColor(on: screen, animated: true)
            }
            .store(in: &c)

            iceBarPanel.publisher(for: \.isVisible)
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak iceBarPanel] isVisible in
                    guard let iceBarPanel, iceBarPanel.isVisible == isVisible else { return }
                    if !isVisible {
                        self?.stopSampling()
                    } else if let screen = iceBarPanel.screen {
                        self?.startSampling(on: screen)
                    }
                }
                .store(in: &c)
        }

        cancellables = c
    }

    /// The explicit show, screen and visibility notifications can all describe
    /// the same opening. Only the first one needs a new strip capture.
    func beginSampling(displayID: CGDirectDisplayID) -> Bool {
        guard periodicRefreshCancellable == nil || lastDisplayID != displayID else { return false }
        if lastDisplayID != displayID {
            colorInfo = nil
            lastDisplayID = displayID
        }
        stopSampling()
        periodicRefreshCancellable = Timer.publish(every: 5, tolerance: 1, on: .main, in: .default)
            .autoconnect()
            .sink { [weak self, weak iceBarPanel] _ in
                guard
                    let self,
                    let iceBarPanel,
                    iceBarPanel.isVisible,
                    let screen = iceBarPanel.screen
                else {
                    return
                }
                self.sampleColor(on: screen, animated: true)
            }
        return true
    }

    func startSampling(on screen: NSScreen) {
        guard beginSampling(displayID: screen.displayID) else { return }
        sampleColor(on: screen, animated: false)
    }

    private func sampleColor(on screen: NSScreen, animated: Bool) {
        let generation = windowImageGeneration
        // The synchronous show finishes positioning the panel before this runs.
        Task { [weak self] in
            guard
                let self, self.windowImageGeneration == generation, self.iceBarPanel?.isVisible == true, await self.updateWindowImage(for: screen), let panel = self.iceBarPanel, panel.isVisible
            else { return }
            withAnimation(animated ? .default : nil) {
                self.updateColorInfo(with: panel.frame, screen: screen)
            }
        }
    }

    func stopSampling() {
        periodicRefreshCancellable?.cancel()
        periodicRefreshCancellable = nil
        clearWindowImage()
    }

    /// Clears windowImage and invalidates any in-flight capture.
    private func clearWindowImage() {
        windowImageGeneration += 1
        windowImage = nil
    }

    /// Captures the menu bar / wallpaper strip for screen.
    ///
    /// Returns true when this call stored the current generation's image.
    /// Don't update colorInfo after false.
    @discardableResult
    private func updateWindowImage(for screen: NSScreen) async -> Bool {
        let windows = WindowInfo.createWindows(option: .onScreen)
        let displayID = screen.displayID

        guard
            let menuBarWindow = WindowInfo.menuBarWindow(from: windows, for: displayID),
            let wallpaperWindow = WindowInfo.wallpaperWindow(from: windows, for: displayID)
        else {
            return false
        }

        let windowIDs = [menuBarWindow.windowID, wallpaperWindow.windowID]
        // Quartz window bounds use a top-left origin. Capture the menu bar
        // window's own frame so the average matches the visible bar body.
        let bounds = menuBarWindow.bounds

        // Stamp before suspending; skip the write if it moved meanwhile.
        windowImageGeneration += 1
        let generation = windowImageGeneration

        let image = await ScreenCapture.captureWindowsAsync(
            with: windowIDs,
            screenBounds: bounds,
            option: .nominalResolution
        )
        guard generation == windowImageGeneration, let image else { return false }
        windowImage = image
        return true
    }

    /// The horizontal position (0...1) of the bar's center within the screen.
    ///
    /// A full-width bar collapses the inset frame to zero width, so the guard
    /// falls back to the middle instead of dividing into NaN.
    static func colorSamplePercentage(frame: CGRect, screenFrame: CGRect) -> CGFloat {
        let insetScreenFrame = screenFrame.insetBy(dx: frame.width / 2, dy: 0)
        guard insetScreenFrame.width > 0 else {
            return 0.5
        }
        return ((frame.midX - insetScreenFrame.minX) / insetScreenFrame.width).clamped(to: 0 ... 1)
    }

    private func updateColorInfo(with frame: CGRect, screen: NSScreen) {
        guard let image = windowImage else {
            return
        }

        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)

        let percentage = Self.colorSamplePercentage(frame: frame, screenFrame: screen.frame)

        // Full height, not only the top pixel row.
        let cropRect = CGRect(
            x: imageBounds.width * percentage,
            y: 0,
            width: 0,
            height: imageBounds.height
        )
        .insetBy(dx: -150, dy: 0)
        .intersection(imageBounds)

        guard
            let croppedImage = image.cropping(to: cropRect),
            let averageColor = croppedImage.averageColor(option: .ignoreAlpha)
        else {
            return
        }

        let next = MenuBarAverageColorInfo(color: averageColor, source: .menuBarWindow)
        guard colorInfo != next else { return }
        colorInfo = next
    }
}
