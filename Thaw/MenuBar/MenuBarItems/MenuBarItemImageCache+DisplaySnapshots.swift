//
//  MenuBarItemImageCache+DisplaySnapshots.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa

extension MenuBarItemImageCache {
    // MARK: Per-Display Snapshots

    /// The live loop already supplies every section for the full editor,
    /// expanded hotkeys and search. Other panels need one snapshot on open.
    func preloadPanelImages() async {
        guard let appState else { return }
        let interval = appState.settings.advanced.iconRefreshInterval
        guard makeNavigationStateSnapshot().needsPanelSnapshot(interval: interval) else { return }
        await recaptureSections(MenuBarSection.Name.allCases, preferredDisplayID: preferredCaptureDisplayID(appState: appState))
    }

    /// Opening the Thaw Bar on a different display needs the new tint promptly.
    func recaptureSection(
        _ section: MenuBarSection.Name,
        preferredDisplayID: CGDirectDisplayID
    ) async {
        await recaptureSections([section], preferredDisplayID: preferredDisplayID)
    }

    private func recaptureSections(
        _ sections: [MenuBarSection.Name],
        preferredDisplayID: CGDirectDisplayID?
    ) async {
        guard let appState, appState.hasPermission(.screenRecording), !Task.isCancelled, let screen = Self.resolveScreen(preferredDisplayID: preferredDisplayID)?.screen, !SpaceInfo.isFullscreen(Bridging.getCurrentSpaceID(for: screen.displayID))
        else { return }

        await withCapturePermit {
            guard appState.hasPermission(.screenRecording) else { return }
            let prefersAppIcon = appState.settings.advanced.alwaysUseAppIconForMenuBarItems
            var capturedTags = [MenuBarItemTag]()
            for section in sections {
                guard !Task.isCancelled else { return }
                let items = appState.itemManager.itemCache.managedItems(for: section).filter {
                    !$0.isControlItem && (!prefersAppIcon || MenuBarItemIconFallback.appIcon(for: $0) == nil)
                }
                guard !items.isEmpty else { continue }
                if section != .visible {
                    // Share the live cadence so opens cannot bypass the SkyLight throttle (#759).
                    await awaitOffscreenRefreshSlot(for: section)
                    guard !Task.isCancelled else { return }
                }
                let captured = await refreshImages(
                    of: items,
                    scale: screen.backingScaleFactor,
                    viaSCK: section == .visible
                )
                if section == .visible { lastSCKRefreshAt = .now }
                capturedTags.append(contentsOf: captured)
            }
            guard !Task.isCancelled, !capturedTags.isEmpty else { return }
            storeImages(for: screen.displayID, capturedTags: capturedTags)
        }
    }

    /// Waits for, then claims, the live-refresh offscreen slot for section.
    @MainActor
    private func awaitOffscreenRefreshSlot(for section: MenuBarSection.Name) async {
        let interval = Duration.seconds(
            MenuBarLiveRefreshPolicy.refreshInterval(
                for: section,
                target: Self.minIconRefreshInterval
            ) ?? MenuBarCaptureService.minAlwaysHiddenInterval
        )
        let now = ContinuousClock.now
        let lastCaptureAt: ContinuousClock.Instant? = switch section {
        case .hidden: lastHiddenRefreshAt
        case .alwaysHidden: lastAlwaysHiddenRefreshAt
        case .visible: nil
        }
        if let lastCaptureAt, now - lastCaptureAt < interval {
            try? await Task.sleep(for: interval - (now - lastCaptureAt))
        }
        guard !Task.isCancelled else { return }
        let claimedAt = ContinuousClock.now
        switch section {
        case .hidden:
            lastHiddenRefreshAt = claimedAt
        case .alwaysHidden:
            lastAlwaysHiddenRefreshAt = claimedAt
        case .visible:
            break
        }
    }

    /// Restores a warm per-display snapshot for the Thaw Bar, or clears the
    /// section when only another screen's bitmaps are available.
    ///
    /// Call before ordering the panel front so it never paints another screen's icons.
    ///
    /// Returns true when a background recapture is still needed (cold or
    /// incomplete warm restore).
    @MainActor
    @discardableResult
    func prepareImagesForDisplay(_ displayID: CGDirectDisplayID, section: MenuBarSection.Name) -> Bool {
        guard let appState else { return true }
        let sectionItems = appState.itemManager.itemCache[section]
        guard !sectionItems.isEmpty else { return false }

        if let stored = imagesByDisplay[displayID], !stored.isEmpty {
            var missingTags = [MenuBarItemTag]()
            for item in sectionItems {
                if let image = Self.image(for: item.tag, in: stored) {
                    images[item.tag] = image
                    updateAccessOrder(for: item.tag)
                } else {
                    missingTags.append(item.tag)
                }
            }
            let applied = sectionItems.count - missingTags.count
            if applied > 0 {
                // Missing items can still resolve to an older window's image.
                // Prune aliases for the whole section, including those misses.
                discardImages(for: missingTags)
                pruneAfterInsertion(of: sectionItems.lazy.map(\.tag))
                lastCaptureDisplayID = displayID
                MenuBarItemImageCache.diagLog.notice(
                    "prepareImagesForDisplay: restored \(applied)/\(sectionItems.count) icons for display \(displayID)"
                )
                return !missingTags.isEmpty
            }
        } else if lastCaptureDisplayID == displayID {
            return !sectionHasCachedImages(section)
        }

        MenuBarItemImageCache.diagLog.notice(
            "prepareImagesForDisplay: no warm cache for display \(displayID); clearing section \(section.logString) to avoid wrong tint"
        )
        discardSupersededImages(for: sectionItems.lazy.map(\.tag))
        clearImages(for: section)
        return true
    }

    /// Snapshots the tags a capture just produced for displayID.
    ///
    /// Only the captured tags: images holds other sections' bitmaps, possibly
    /// from another display. Entries gone from images are dropped.
    @MainActor
    func storeImages(
        for displayID: CGDirectDisplayID,
        capturedTags: some Sequence<MenuBarItemTag>
    ) {
        var snapshot = (imagesByDisplay[displayID] ?? [:]).filter { images[$0.key] != nil }
        for tag in capturedTags {
            if let image = Self.image(for: tag, in: images) {
                snapshot[tag] = image
            }
        }
        guard !snapshot.isEmpty else { return }
        imagesByDisplay[displayID] = snapshot
        lastCaptureDisplayID = displayID
        pruneDisconnectedDisplayCaches()
        enforcePerDisplayCacheLimit()
    }

    @MainActor
    private func pruneDisconnectedDisplayCaches() {
        let connected = Set(NSScreen.screens.map(\.displayID))
        imagesByDisplay = imagesByDisplay.filter { connected.contains($0.key) }
    }

    /// Caps total icons retained across per-display snapshots.
    @MainActor
    private func enforcePerDisplayCacheLimit() {
        let total = imagesByDisplay.values.reduce(0) { $0 + $1.count }
        let limit = Self.maxCacheSize * max(imagesByDisplay.count, 1)
        guard total > limit else { return }

        let standing = lastCaptureDisplayID
        let victims = imagesByDisplay.keys.filter { $0 != standing }
        for displayID in victims {
            imagesByDisplay.removeValue(forKey: displayID)
            let remaining = imagesByDisplay.values.reduce(0) { $0 + $1.count }
            if remaining <= limit {
                return
            }
        }

        if var standingImages = standing.flatMap({ imagesByDisplay[$0] }),
           standingImages.count > Self.maxCacheSize
        {
            let keys = Array(standingImages.keys.prefix(standingImages.count - Self.maxCacheSize))
            for key in keys {
                standingImages.removeValue(forKey: key)
            }
            if let standing {
                imagesByDisplay[standing] = standingImages
            }
        }
    }

    /// Prepares icons for displayID and reports whether a fresh capture is needed.
    @MainActor
    func prepareImagesForThawBar(
        displayID: CGDirectDisplayID,
        section: MenuBarSection.Name
    ) -> Bool {
        prepareImagesForDisplay(displayID, section: section)
    }

    @MainActor
    private func sectionHasCachedImages(_ section: MenuBarSection.Name) -> Bool {
        guard let appState else { return false }
        let items = appState.itemManager.itemCache[section]
        guard !items.isEmpty else { return true }
        let keys = Set(images.keys)
        return items.contains { keys.contains($0.tag) }
    }
}
