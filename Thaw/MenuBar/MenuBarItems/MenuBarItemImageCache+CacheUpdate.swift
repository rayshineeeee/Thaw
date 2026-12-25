//
//  MenuBarItemImageCache+CacheUpdate.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import Collections
import os.lock

extension MenuBarItemImageCache {
    // MARK: Update Cache

    /// Display to capture from while a consumer is visible.
    ///
    /// Prefer the Thaw Bar's screen when it is presented so a cross-display
    /// open does not keep sampling the previous menu bar's icon tint.
    @MainActor
    func preferredCaptureDisplayID(
        appState: AppState,
        override: CGDirectDisplayID? = nil
    ) -> CGDirectDisplayID? {
        if let override {
            return override
        }
        if appState.navigationState.isIceBarPresented, let iceBarDisplayID = appState.menuBarManager.iceBarPanelIfCreated?.screen?.displayID {
            return iceBarDisplayID
        }
        return appState.itemManager.itemCache.displayID
    }

    /// Updates the cache for the given sections unconditionally.
    ///
    /// preferredDisplayID: When set (e.g. the Thaw Bar's screen),
    /// capture from that display instead of the standing item-cache display.
    @MainActor
    func updateCacheWithoutChecks(
        sections: [MenuBarSection.Name],
        preferredDisplayID: CGDirectDisplayID? = nil
    ) async {
        guard !sections.isEmpty else { return }
        await withCapturePermit {
            await performCacheUpdateWithoutChecks(
                sections: sections,
                preferredDisplayID: preferredDisplayID
            )
        }
    }

    /// Runs one capture operation at a time across live and explicit refreshes.
    @MainActor
    func withCapturePermit(_ operation: @MainActor () async -> Void) async {
        do {
            try await captureSemaphore.wait()
        } catch {
            return
        }
        if !Task.isCancelled {
            await operation()
        }
        // A one-shot snapshot with refresh off has no loop to stop later.
        // Recycle under the permit so the next batch cannot race shutdown.
        if appState != nil, liveRefreshTask == nil {
            await MenuBarCaptureService.Connection.shared.recycle()
        }
        await captureSemaphore.signal()
    }

    @MainActor
    private func performCacheUpdateWithoutChecks(
        sections: [MenuBarSection.Name],
        preferredDisplayID: CGDirectDisplayID? = nil
    ) async {
        guard let appState else {
            MenuBarItemImageCache.diagLog.warning("updateCacheWithoutChecks: appState is nil, aborting")
            return
        }

        let hasScreenRecording = appState.hasPermission(.screenRecording)
        guard hasScreenRecording else {
            MenuBarItemImageCache.diagLog.debug("updateCacheWithoutChecks: no screen recording permission, aborting")
            return
        }

        let resolvedPreferred = preferredCaptureDisplayID(appState: appState, override: preferredDisplayID)
        guard let resolvedScreen = Self.resolveScreen(preferredDisplayID: resolvedPreferred) else {
            MenuBarItemImageCache.diagLog.warning("updateCacheWithoutChecks: no connected screens available, aborting")
            return
        }
        let screen = resolvedScreen.screen
        if resolvedScreen.usedFallback, let resolvedPreferred {
            MenuBarItemImageCache.diagLog.warning(
                "updateCacheWithoutChecks: cached displayID \(resolvedPreferred) is not connected; using displayID \(screen.displayID)"
            )
        }

        // Capturing over a full-screen app lights the screen recording indicator.
        if SpaceInfo.isFullscreen(Bridging.getCurrentSpaceID(for: screen.displayID)) {
            MenuBarItemImageCache.diagLog.debug("updateCacheWithoutChecks: display \(screen.displayID) shows a full-screen Space, skipping capture")
            return
        }

        let scale = screen.backingScaleFactor
        MenuBarItemImageCache.diagLog.notice("updateCacheWithoutChecks: displayID=\(screen.displayID) backingScaleFactor=\(Double(scale)) hasNotch=\(screen.hasNotch) menuBarHeight=\(Double(screen.getMenuBarHeightEstimate())) sections=\(sections.map(\.logString))")
        var newImages = [MenuBarItemTag: CapturedImage]()

        for section in sections {
            guard !Task.isCancelled else {
                MenuBarItemImageCache.diagLog.debug("updateCacheWithoutChecks: cancelled before capturing \(section.logString)")
                return
            }

            guard !appState.itemManager.itemCache[section].isEmpty else {
                continue
            }

            let sectionImages = await captureImages(
                for: section,
                scale: scale,
                appState: appState
            )

            guard !sectionImages.isEmpty else {
                // Expected for off-screen sections, which refreshImages handles.
                MenuBarItemImageCache.diagLog.debug(
                    "captureImages: no images captured for \(section.logString) (off-screen or transient failure)"
                )
                continue
            }

            newImages.merge(sectionImages) { _, new in new }
        }

        guard !Task.isCancelled else {
            MenuBarItemImageCache.diagLog.debug("updateCacheWithoutChecks: cancelled before applying cache update")
            return
        }

        let displayID = screen.displayID

        await MainActor.run { [newImages, displayID] in
            let beforeCount = images.count

            // Keep images of recently failed tags; their window may have briefly
            // vanished, and dropping them shows empty icons.
            let recentlyFailedTags = failedCapturesLock.withLock { Set($0.keys) }

            _ = validateAndCleanupInvalidEntries(preserving: recentlyFailedTags)

            for tag in newImages.keys {
                updateAccessOrder(for: tag)
            }

            images.merge(newImages) { _, new in new }
            pruneAfterInsertion(of: newImages.keys)

            accessOrder = OrderedSet(accessOrder.lazy.filter { self.images[$0] != nil })

            let afterCount = images.count
            let finalAccessOrderCount = accessOrder.count
            let totalRemoved = beforeCount - afterCount

            if afterCount > 30 || totalRemoved > 0 {
                MenuBarItemImageCache.diagLog.info(
                    "Image cache: \(afterCount) images, LRU order: \(finalAccessOrderCount) entries (removed \(totalRemoved) stale+invalid images)"
                )
            }

            if afterCount != finalAccessOrderCount {
                MenuBarItemImageCache.diagLog.warning(
                    "Cache inconsistency: \(afterCount) cached images vs \(finalAccessOrderCount) LRU entries"
                )
            }

            if !newImages.isEmpty {
                storeImages(for: displayID, capturedTags: newImages.keys)
            }
        }
    }

    func containsTagMatchingIgnoringWindowID(
        _ tags: Set<MenuBarItemTag>,
        target: MenuBarItemTag
    ) -> Bool {
        for tag in tags where tag.matchesIgnoringWindowID(target) {
            return true
        }
        return false
    }

    /// Updates the cache for the given sections, if necessary.
    func updateCache(
        sections: [MenuBarSection.Name],
        skipRecentMoveCheck: Bool = false,
        allowBackgroundCapture: Bool = false,
        nav: NavigationStateSnapshot? = nil
    ) async {
        guard let appState else {
            MenuBarItemImageCache.diagLog.debug("updateCache: appState is nil, skipping")
            return
        }

        let navSnapshot: NavigationStateSnapshot = if let nav {
            nav
        } else {
            await MainActor.run {
                makeNavigationStateSnapshot()
            }
        }

        if !allowBackgroundCapture {
            guard navSnapshot.hasVisibleConsumer else {
                // Normal when nothing visible needs icons.
                return
            }
        }

        if !skipRecentMoveCheck {
            guard
                !appState.itemManager.lastMoveOperationOccurred(
                    within: .seconds(1)
                )
            else {
                MenuBarItemImageCache.diagLog.debug(
                    "Skipping item image cache due to recent item movement"
                )
                return
            }

            // Avoids a stale cache between reset passes.
            if appState.itemManager.isResettingLayout {
                MenuBarItemImageCache.diagLog.debug(
                    "Skipping item image cache because layout reset is in progress"
                )
                return
            }
        }

        MenuBarItemImageCache.diagLog.debug("updateCache: proceeding with cache update for \(sections.count) sections (iceBar=\(navSnapshot.isIceBarPresented), search=\(navSnapshot.isSearchPresented), background=\(allowBackgroundCapture))")
        await updateCacheWithoutChecks(sections: sections)
    }

    /// A completed layout apply can refresh the open editor immediately.
    /// A background restore still needs item discovery, but no screenshots.
    @MainActor
    func updateCache(nav: NavigationStateSnapshot? = nil, afterLayoutChange: Bool = false) async {
        guard let appState else {
            return
        }

        let navSnapshot = nav ?? makeNavigationStateSnapshot()
        let layoutPaneOpen = afterLayoutChange && isSettingsPaneOpen
        let sections = navSnapshot.consumerSections(
            iceBarSection: appState.menuBarManager.iceBarPanelIfCreated?.currentSection,
            layoutPaneOpen: layoutPaneOpen
        )
        guard !sections.isEmpty else { return }

        await updateCache(
            sections: sections,
            skipRecentMoveCheck: afterLayoutChange || navSnapshot.isIceBarPresented,
            allowBackgroundCapture: layoutPaneOpen,
            nav: navSnapshot
        )
    }

    @MainActor
    func clearImages(for section: MenuBarSection.Name) {
        guard let appState else {
            return
        }
        discardImages(for: appState.itemManager.itemCache[section].map(\.tag))
        if images.isEmpty {
            lastCaptureDisplayID = nil
        }
    }

    // MARK: Cache Failed

    /// Whether caching failed for the given section.
    @MainActor
    func cacheFailed(for section: MenuBarSection.Name) -> Bool {
        let hasPermission = ScreenCapture.cachedCheckPermissions()
        guard hasPermission else {
            MenuBarItemImageCache.diagLog.debug("cacheFailed(\(section.logString)): no screen recording permission (cachedCheckPermissions=false)")
            return true
        }
        let items = appState?.itemManager.itemCache[section] ?? []
        guard !items.isEmpty else {
            return false
        }
        for item in items where images[item.tag] != nil {
            return false
        }
        MenuBarItemImageCache.diagLog.debug("cacheFailed(\(section.logString)): no cached images found for \(items.count) items in section (total cached images: \(images.count))")
        return true
    }
}
