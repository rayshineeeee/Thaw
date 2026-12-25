//
//  MenuBarItemImageCache+LiveRefresh.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa

extension MenuBarItemImageCache {
    // MARK: Live Refresh

    /// Snapshot of navigation state read in a single MainActor hop.
    struct NavigationStateSnapshot {
        let isIceBarPresented: Bool
        let isSearchPresented: Bool
        let isAppFrontmost: Bool
        let isSettingsPresented: Bool
        let settingsNavigationIdentifier: SettingsNavigationIdentifier?
        let isItemHotkeyListExpanded: Bool
        let prefersAppIcon: Bool

        var needsAllSections: Bool {
            guard !prefersAppIcon else { return false }
            if isSearchPresented { return true }
            guard isAppFrontmost, isSettingsPresented else { return false }
            return settingsNavigationIdentifier == .menuBarLayout
                || (settingsNavigationIdentifier == .hotkeys && isItemHotkeyListExpanded)
        }

        /// A standalone editor and Simple Mode can show rows outside the
        /// Layout tab. They need a first snapshot even with a warm item list.
        func needsPanelSnapshot(interval: TimeInterval) -> Bool {
            !needsAllSections || interval <= 0
        }

        var hasVisibleConsumer: Bool {
            needsAllSections || (isIceBarPresented && !prefersAppIcon)
        }

        /// An attention trigger can keep the loop alive with no visible UI.
        /// Only add whole sections that the UI actually draws.
        func consumerSections(iceBarSection: MenuBarSection.Name?) -> [MenuBarSection.Name] {
            if needsAllSections { return MenuBarSection.Name.allCases }
            guard isIceBarPresented, !prefersAppIcon, let iceBarSection else { return [] }
            return [iceBarSection]
        }
    }

    /// Builds a NavigationStateSnapshot in a single MainActor hop.
    @MainActor
    func makeNavigationStateSnapshot() -> NavigationStateSnapshot {
        guard let appState else {
            return NavigationStateSnapshot(
                isIceBarPresented: false,
                isSearchPresented: false,
                isAppFrontmost: false,
                isSettingsPresented: false,
                settingsNavigationIdentifier: nil,
                isItemHotkeyListExpanded: false,
                prefersAppIcon: false
            )
        }
        return NavigationStateSnapshot(
            isIceBarPresented: appState.navigationState.isIceBarPresented,
            isSearchPresented: appState.navigationState.isSearchPresented,
            isAppFrontmost: appState.navigationState.isAppFrontmost,
            isSettingsPresented: appState.navigationState.isSettingsPresented,
            settingsNavigationIdentifier: appState.navigationState.settingsNavigationIdentifier,
            isItemHotkeyListExpanded: isItemHotkeyListExpanded,
            prefersAppIcon: appState.settings.advanced.alwaysUseAppIconForMenuBarItems
        )
    }

    /// A background capture runs only for a visible consumer, or when requested
    /// while the layout pane is open (#759).
    static nonisolated func shouldAllowBackgroundCapture(
        hasVisibleConsumer: Bool,
        allowBackgroundCapture: Bool,
        isSettingsPaneOpen: Bool
    ) -> Bool {
        hasVisibleConsumer || (allowBackgroundCapture && isSettingsPaneOpen)
    }

    /// Reuse a whole section without building a set of identifiers on every
    /// frame. Only trigger-specific requests need to inspect individual tags.
    static nonisolated func requiredCaptureItems(
        availableItems: [MenuBarItem],
        consumerNeedsWholeSection: Bool,
        globalAttentionNeedsWholeSection: Bool,
        attentionTriggerIdentifiers: Set<String>
    ) -> [MenuBarItem] {
        if consumerNeedsWholeSection || globalAttentionNeedsWholeSection {
            return availableItems
        }
        guard !attentionTriggerIdentifiers.isEmpty else { return [] }
        return availableItems.filter { attentionTriggerIdentifiers.contains($0.tag.tagIdentifier) }
    }

    /// Refreshes the cache for currently visible consumers, or keeps a warm
    /// background snapshot ready for the layout settings pane when no consumer
    /// is visible.
    func refreshVisibleConsumersOrPrewarmLayoutCache(allowBackgroundCapture: Bool = false) async {
        guard appState != nil else {
            return
        }

        let nav = await MainActor.run {
            makeNavigationStateSnapshot()
        }

        let hasVisibleConsumer = nav.hasVisibleConsumer

        // Background capture is gated by isSettingsPaneOpen (#759).
        guard Self.shouldAllowBackgroundCapture(
            hasVisibleConsumer: hasVisibleConsumer,
            allowBackgroundCapture: allowBackgroundCapture,
            isSettingsPaneOpen: isSettingsPaneOpen
        ) else {
            return
        }

        if hasVisibleConsumer {
            await updateCache(nav: nav)
        } else {
            await updateCache(
                sections: MenuBarSection.Name.allCases,
                allowBackgroundCapture: true,
                nav: nav
            )
        }
    }

    static func hasAttentionTargets(
        in cache: MenuBarItemManager.ItemCache,
        global: Bool,
        identifiers: Set<String>
    ) -> Bool {
        if global, !cache[.hidden].isEmpty || !cache[.alwaysHidden].isEmpty { return true }
        guard !identifiers.isEmpty else { return false }
        return MenuBarSection.Name.allCases.contains { section in
            cache[section].contains { identifiers.contains($0.tag.tagIdentifier) }
        }
    }

    @MainActor
    func startLiveRefreshIfNeeded(restart: Bool = false) {
        guard let appState else {
            liveRefreshTask?.cancel()
            liveRefreshTask = nil
            return
        }

        let nav = makeNavigationStateSnapshot()
        let settings = appState.settings.advanced
        let needsRefresh = MenuBarLiveRefreshPolicy.shouldRun(
            interval: settings.iconRefreshInterval,
            hasPermission: appState.hasPermission(.screenRecording),
            hasVisibleConsumer: nav.hasVisibleConsumer,
            hasAttentionDemand: Self.hasAttentionTargets(
                in: appState.itemManager.itemCache,
                global: settings.surfaceItemsSeekingAttention,
                identifiers: attentionDetectionItemIdentifiers
            )
        )
        guard needsRefresh else {
            guard let task = liveRefreshTask else { return }
            liveRefreshTask = nil
            task.cancel()
            Task { [weak self] in
                await task.value
                guard let self, self.liveRefreshTask == nil else { return }
                // Drain outstanding snapshots and recycle only if still idle.
                await self.withCapturePermit {}
            }
            return
        }

        guard restart || liveRefreshTask == nil else { return }
        liveRefreshTask?.cancel()
        lastSCKRefreshAt = nil
        lastHiddenRefreshAt = nil
        lastAlwaysHiddenRefreshAt = nil
        liveRefreshTask = Task { [weak self] in
            await self?.runLiveRefreshLoop()
        }
    }

    /// The centralized live refresh loop for image updates.
    ///
    /// One loop serves every consumer view. Capture and decoding run off the main actor.
    @MainActor
    private func runLiveRefreshLoop() async {
        MenuBarItemImageCache.diagLog.debug("Live refresh loop started")

        var deferredHidden = false
        while !Task.isCancelled {
            guard let appState = self.appState else { break }
            let interval = appState.settings.advanced.iconRefreshInterval
            // The settings observer restarts the loop if capture becomes available.
            guard interval > 0, appState.hasPermission(.screenRecording) else { break }

            let nav = makeNavigationStateSnapshot()

            let preferredDisplayID = preferredCaptureDisplayID(appState: appState)
            guard let resolvedScreen = Self.resolveScreen(preferredDisplayID: preferredDisplayID) else {
                MenuBarItemImageCache.diagLog.warning("liveRefresh: no connected screens available, skipping")
                try? await Task.sleep(for: .seconds(max(interval, Self.minIconRefreshInterval)))
                continue
            }
            let screen = resolvedScreen.screen
            if resolvedScreen.usedFallback, let preferredDisplayID {
                MenuBarItemImageCache.diagLog.warning(
                    "liveRefresh: cached displayID \(preferredDisplayID) is not connected; using displayID \(screen.displayID)"
                )
            }

            let consumerSections = nav.consumerSections(
                iceBarSection: appState.menuBarManager.iceBarPanelIfCreated?.currentSection
            )

            let globalAttentionDetection = appState.settings.advanced.surfaceItemsSeekingAttention
            let triggerAttentionIdentifiers = attentionDetectionItemIdentifiers
            guard !consumerSections.isEmpty
                || globalAttentionDetection
                || !triggerAttentionIdentifiers.isEmpty
            else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }

            // Every section, so trigger demand follows a watched item that moves.
            let sections = MenuBarSection.Name.allCases

            if appState.itemManager.lastMoveOperationOccurred(within: .seconds(2))
                || appState.itemManager.isResettingLayout
            {
                try? await Task.sleep(for: .seconds(max(interval, Self.minIconRefreshInterval)))
                continue
            }

            // Capturing over a full-screen app lights the screen recording indicator.
            if SpaceInfo.isFullscreen(Bridging.getCurrentSpaceID(for: screen.displayID)) {
                try? await Task.sleep(for: .seconds(max(interval, Self.minIconRefreshInterval)))
                continue
            }

            let scale = screen.backingScaleFactor
            let now = ContinuousClock.now
            var needsVisible = false

            var hiddenItems = [MenuBarItem]()
            var alwaysHiddenItems = [MenuBarItem]()
            var capturedTags = [MenuBarItemTag]()

            for section in sections {
                let items = Self.requiredCaptureItems(
                    availableItems: appState.itemManager.itemCache.managedItems(for: section),
                    consumerNeedsWholeSection: consumerSections.contains(section),
                    globalAttentionNeedsWholeSection: globalAttentionDetection && section != .visible,
                    attentionTriggerIdentifiers: triggerAttentionIdentifiers
                )
                guard !items.isEmpty else { continue }
                guard let sectionInterval = MenuBarLiveRefreshPolicy.refreshInterval(
                    for: section,
                    target: interval
                ) else { continue }
                let duration = Duration.seconds(sectionInterval)

                switch section {
                case .visible:
                    needsVisible = true
                    if MenuBarLiveRefreshPolicy.isDue(
                        lastCaptureAt: lastSCKRefreshAt,
                        now: now,
                        interval: duration
                    ) {
                        lastSCKRefreshAt = now
                        MenuBarItemImageCache.diagLog.debug(
                            "liveRefresh (SCK): section=\(section.logString) items=\(items.count)"
                        )
                        await withCapturePermit {
                            let captured = await refreshImages(of: items, scale: scale, viaSCK: true)
                            capturedTags.append(contentsOf: captured)
                        }
                    }
                case .hidden:
                    hiddenItems = items
                case .alwaysHidden:
                    alwaysHiddenItems = items
                }
            }

            // One offscreen request in flight. Always Hidden goes first when
            // both are due so Hidden at 30 fps cannot starve its 1 fps slot.
            let hiddenInterval = MenuBarLiveRefreshPolicy.refreshInterval(for: .hidden, target: interval)
            let alwaysInterval = MenuBarLiveRefreshPolicy.refreshInterval(for: .alwaysHidden, target: interval)
            let hiddenDue = !hiddenItems.isEmpty
                && hiddenInterval != nil
                && MenuBarLiveRefreshPolicy.isDue(
                    lastCaptureAt: lastHiddenRefreshAt,
                    now: now,
                    interval: .seconds(hiddenInterval ?? interval)
                )
            let alwaysDue = !alwaysHiddenItems.isEmpty
                && alwaysInterval != nil
                && MenuBarLiveRefreshPolicy.isDue(
                    lastCaptureAt: lastAlwaysHiddenRefreshAt,
                    now: now,
                    interval: .seconds(alwaysInterval ?? 1)
                )

            let selected = MenuBarLiveRefreshPolicy.nextOffscreenSection(
                hiddenDue: hiddenDue,
                alwaysHiddenDue: alwaysDue,
                deferredHidden: deferredHidden
            )
            deferredHidden = hiddenDue && selected == .alwaysHidden
            switch selected {
            case .hidden:
                lastHiddenRefreshAt = now
                MenuBarItemImageCache.diagLog.debug("liveRefresh (capture): hidden items=\(hiddenItems.count)")
                await withCapturePermit {
                    let captured = await refreshImages(of: hiddenItems, scale: scale)
                    capturedTags.append(contentsOf: captured)
                }
            case .alwaysHidden:
                lastAlwaysHiddenRefreshAt = now
                MenuBarItemImageCache.diagLog.debug(
                    "liveRefresh (capture): alwaysHidden items=\(alwaysHiddenItems.count)"
                )
                await withCapturePermit {
                    let captured = await refreshImages(of: alwaysHiddenItems, scale: scale)
                    capturedTags.append(contentsOf: captured)
                }
            case .visible, nil:
                break
            }

            if !capturedTags.isEmpty, !Task.isCancelled {
                storeImages(for: screen.displayID, capturedTags: capturedTags)
            }

            let nextWake = MenuBarLiveRefreshPolicy.nextWake(
                visible: needsVisible ? lastSCKRefreshAt : nil,
                hidden: hiddenItems.isEmpty ? nil : lastHiddenRefreshAt,
                alwaysHidden: alwaysHiddenItems.isEmpty ? nil : lastAlwaysHiddenRefreshAt,
                deferredHidden: deferredHidden,
                target: interval,
                now: .now
            )
            try? await Task.sleep(until: nextWake, clock: .continuous)
        }

        MenuBarItemImageCache.diagLog.debug("Live refresh loop stopped")
    }
}
