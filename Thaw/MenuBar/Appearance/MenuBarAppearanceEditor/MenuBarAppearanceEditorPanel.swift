//
//  MenuBarAppearanceEditorPanel.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import Observation
import SwiftUI

/// A popover that contains a portable version of the menu bar
/// appearance editor interface.
@MainActor
final class MenuBarAppearanceEditorPanel: NSObject, NSPopoverDelegate {
    /// The default screen to show the popover on.
    static var defaultScreen: NSScreen? {
        NSScreen.screenWithMouse ?? NSScreen.main
    }

    private weak var appState: AppState?

    private var appearanceObserver: AnyCancellable?

    /// Observes appearanceManager.effectiveConfiguration to keep the
    /// popover's content size in sync.
    private var appearanceConfigurationObservationTask: Task<Void, Never>?

    /// The underlying popover.
    private var popover: NSPopover?

    var isShown: Bool {
        popover?.isShown == true
    }

    /// Anchors the popover to the top of the screen.
    private let anchorWindow = PopoverAnchorWindow()

    @MainActor
    deinit {
        appearanceConfigurationObservationTask?.cancel()
    }

    /// Sets up the popover.
    func performSetup(with appState: AppState) {
        self.appState = appState
    }

    /// Shows the popover on the given screen.
    func show(on screen: NSScreen, onDone: (() -> Void)? = nil) {
        guard
            let appState,
            let anchorView = anchorWindow.anchorView(for: screen)
        else {
            return
        }
        close()
        popover = makePopover(appState: appState, onDone: onDone)
        updateContentSize()
        popover?.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)

        Task { @MainActor [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.popover?.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the popover if it is shown.
    func close() {
        popover?.performClose(nil)
        releasePopover()
    }

    // MARK: NSPopoverDelegate

    func popoverWillShow(_: Notification) {
        NSColorPanel.shared.hidesOnDeactivate = false
        if let appState {
            configureObservers(with: appState)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard popover == nil || (notification.object as? NSPopover) === popover else {
            return
        }
        releasePopover()
        anchorWindow.orderOut()
        NSColorPanel.shared.hidesOnDeactivate = true
        NSColorPanel.shared.close()
    }

    // MARK: Private

    private func releasePopover() {
        appearanceObserver = nil
        appearanceConfigurationObservationTask?.cancel()
        appearanceConfigurationObservationTask = nil
        popover = nil
    }

    private func configureObservers(with appState: AppState) {
        appearanceObserver = NSApp.publisher(for: \.effectiveAppearance)
            .sink { [weak self] appearance in
                self?.popover?.appearance = appearance
            }

        appearanceConfigurationObservationTask?.cancel()
        appearanceConfigurationObservationTask = Task { [weak self, weak appState] in
            guard !Task.isCancelled else { return }
            let changes = observedValues { appState?.appearanceManager.effectiveConfiguration }
            for await _ in changes {
                guard !Task.isCancelled, let self else { return }
                self.updateContentSize()
            }
        }
    }

    private func makePopover(appState: AppState, onDone: (() -> Void)?) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .semitransient
        popover.animates = true
        popover.delegate = self
        popover.appearance = NSApp.effectiveAppearance

        let controller = MenuBarAppearanceEditorHostingController(appState: appState, onDone: onDone)
        popover.contentViewController = controller
        return popover
    }

    private func updateContentSize() {
        guard
            let popover,
            let hostingController = popover.contentViewController as? MenuBarAppearanceEditorHostingController
        else {
            return
        }
        hostingController.updatePreferredContentSize()
        popover.contentSize = hostingController.preferredContentSize
    }
}

// MARK: - MenuBarAppearanceEditorHostingController

@MainActor
private final class MenuBarAppearanceEditorHostingController: NSHostingController<MenuBarAppearanceEditorContentView> {
    private weak var appState: AppState?

    init(appState: AppState, onDone: (() -> Void)?) {
        self.appState = appState
        super.init(rootView: MenuBarAppearanceEditorContentView(appState: appState, onDone: onDone))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updatePreferredContentSize() {
        guard let appState else {
            preferredContentSize = NSSize(width: 525, height: 745)
            return
        }
        let configuration = appState.appearanceManager.effectiveConfiguration
        let baseHeight: CGFloat = configuration.isDynamic ? 755 : 555
        let shapeBonus: CGFloat = configuration.shapeKind == .noShape ? 0 : 105
        let headingBonus: CGFloat = 32
        let tintOpacityBonus: CGFloat = {
            guard configuration.shapeKind != .noShape, !configuration.isDynamic, configuration.current.tintKind != .noTint else { return 0 }
            return 80
        }()
        let backgroundBonus: CGFloat = {
            guard configuration.current.backgroundKind != .none else { return 0 }
            var height: CGFloat = 45 // style picker + opacity + shadow
            if configuration.current.backgroundHasBorder {
                height += 80 // border color + width
            }
            return height
        }()
        preferredContentSize = NSSize(width: 525, height: baseHeight + shapeBonus + headingBonus + tintOpacityBonus + backgroundBonus)
        view.setFrameSize(preferredContentSize)
    }
}

// MARK: - MenuBarAppearanceEditorContentView

private struct MenuBarAppearanceEditorContentView: View {
    let appState: AppState
    let onDone: (() -> Void)?

    var body: some View {
        MenuBarAppearanceEditor(
            appearanceManager: appState.appearanceManager,
            location: .panel,
            onDone: onDone
        )
        .environment(appState)
    }
}
