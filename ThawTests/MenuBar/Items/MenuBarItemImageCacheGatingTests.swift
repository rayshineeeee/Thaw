//
//  MenuBarItemImageCacheGatingTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// Background capture of offscreen sections goes through a SkyLight path that
/// leaks WindowServer memory (#759), so it is gated on the settings pane being
/// open now, not ever.
@Suite("Menu bar item image cache gating")
struct MenuBarItemImageCacheGatingTests {
    private func selectedTitles(
        availableIdentifiers: [String],
        consumerNeedsWholeSection: Bool,
        globalAttentionNeedsWholeSection: Bool,
        attentionTriggerIdentifiers: Set<String>
    ) -> [String] {
        let items = availableIdentifiers.enumerated().map { index, title in
            MenuBarItem.fixture(
                tag: .appItem(bundleID: "test", title: title),
                windowID: UInt32(index + 1)
            )
        }
        return MenuBarItemImageCache.requiredCaptureItems(
            availableItems: items,
            consumerNeedsWholeSection: consumerNeedsWholeSection,
            globalAttentionNeedsWholeSection: globalAttentionNeedsWholeSection,
            attentionTriggerIdentifiers: Set(attentionTriggerIdentifiers.map { "test:\($0)" })
        ).map(\.tag.title)
    }

    @Test("Attention sampling stops and resumes when watched items disappear and reappear")
    @MainActor
    func attentionNeedsAnAvailableItem() {
        let item = MenuBarItem.fixture(tag: .appItem(bundleID: "test", title: "mail"), windowID: 1)
        var cache = MenuBarItemManager.ItemCache(displayID: nil)
        func needsAttention(global: Bool = false, identifiers: Set<String> = []) -> Bool {
            MenuBarItemImageCache.hasAttentionTargets(in: cache, global: global, identifiers: identifiers)
        }
        #expect(!needsAttention(global: true))
        #expect(!needsAttention(identifiers: ["test:mail"]))
        cache[.visible] = [item]
        #expect(!needsAttention(global: true))
        #expect(needsAttention(identifiers: ["test:mail"]))
        cache[.visible] = []
        #expect(!needsAttention(identifiers: ["test:mail"]))
        for section in [MenuBarSection.Name.hidden, .alwaysHidden] {
            cache[section] = [item]
            #expect(needsAttention(global: true))
            #expect(needsAttention(identifiers: ["test:mail"]))
            #expect(!needsAttention(identifiers: ["test:calendar"]))
            cache[section] = []
        }
    }

    @Test("Simple Mode, standalone panels and disabled live refresh need an initial snapshot")
    @MainActor
    func panelNeedsFirstSnapshot() {
        func needsSnapshot(
            tab: SettingsNavigationIdentifier?,
            interval: Double = 1,
            search: Bool = false,
            prefersAppIcon: Bool = false
        ) -> Bool {
            MenuBarItemImageCache.NavigationStateSnapshot(
                isIceBarPresented: false,
                isSearchPresented: search,
                isAppFrontmost: true,
                isSettingsPresented: tab != nil,
                settingsNavigationIdentifier: tab,
                isItemHotkeyListExpanded: tab == .hotkeys,
                prefersAppIcon: prefersAppIcon
            ).needsPanelSnapshot(interval: interval)
        }
        #expect(needsSnapshot(tab: nil))
        #expect(needsSnapshot(tab: .general))
        #expect(!needsSnapshot(tab: .menuBarLayout))
        #expect(!needsSnapshot(tab: .hotkeys))
        #expect(!needsSnapshot(tab: nil, search: true))
        #expect(needsSnapshot(tab: .menuBarLayout, interval: 0))
        #expect(needsSnapshot(tab: .hotkeys, interval: 0))
        #expect(needsSnapshot(tab: nil, interval: 0, search: true))
        #expect(needsSnapshot(tab: .menuBarLayout, prefersAppIcon: true))
    }

    @Test("Cancellation skips pending capture work and leaves the permit available")
    @MainActor
    func cancellationReleasesCapturePermit() async {
        let cache = MenuBarItemImageCache()
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await cache.withCapturePermit { Issue.record("Ran cancelled capture") }
        }
        await cancelled.value
        var ran = false
        await cache.withCapturePermit { ran = true }
        #expect(ran)
    }

    @Test("Trigger filtering preserves section order and matching duplicate windows")
    func triggerSelectionPreservesWindowOrder() {
        let selected = selectedTitles(
            availableIdentifiers: ["one", "two", "one", "three", "two"],
            consumerNeedsWholeSection: false,
            globalAttentionNeedsWholeSection: false,
            attentionTriggerIdentifiers: ["two", "one"]
        )
        #expect(selected == ["one", "two", "one", "two"])
    }

    @Test("A background layout apply needs screenshots only for open editors showing previews")
    @MainActor
    func layoutApplyDemand() {
        for prefersAppIcon in [false, true] {
            let nav = MenuBarItemImageCache.NavigationStateSnapshot(
                isIceBarPresented: false,
                isSearchPresented: false,
                isAppFrontmost: false,
                isSettingsPresented: false,
                settingsNavigationIdentifier: nil,
                isItemHotkeyListExpanded: false,
                prefersAppIcon: prefersAppIcon
            )
            #expect(nav.consumerSections(iceBarSection: nil).isEmpty)
            let expected = prefersAppIcon ? [] : MenuBarSection.Name.allCases
            #expect(nav.consumerSections(iceBarSection: nil, layoutPaneOpen: true) == expected)
        }
    }

    @Test("Background image updates stop when the last layout editor disappears")
    @MainActor
    func overlappingLayoutEditors() {
        let cache = MenuBarItemImageCache()
        #expect(!cache.isSettingsPaneOpen)
        cache.markSettingsPaneOpened()
        cache.markSettingsPaneOpened()
        cache.markSettingsPaneClosed()
        #expect(cache.isSettingsPaneOpen)
        cache.markSettingsPaneClosed()
        #expect(!cache.isSettingsPaneOpen)
    }

    @Test("An unfocused layout pane does not widen a background attention request")
    @MainActor
    func backgroundLayoutKeepsTriggerCapturesNarrow() {
        let nav = MenuBarItemImageCache.NavigationStateSnapshot(
            isIceBarPresented: false,
            isSearchPresented: false,
            isAppFrontmost: false,
            isSettingsPresented: true,
            settingsNavigationIdentifier: .menuBarLayout,
            isItemHotkeyListExpanded: false,
            prefersAppIcon: false
        )
        let sections = nav.consumerSections(iceBarSection: nil)
        #expect(!nav.hasVisibleConsumer)
        #expect(sections.isEmpty)
        let required = selectedTitles(
            availableIdentifiers: ["mail", "calendar", "battery"],
            consumerNeedsWholeSection: sections.contains(.hidden),
            globalAttentionNeedsWholeSection: false,
            attentionTriggerIdentifiers: ["calendar"]
        )
        #expect(required == ["calendar"])
    }

    @Test("App icons suppress UI demand without suppressing global attention")
    @MainActor
    func appIconModeKeepsGlobalAttention() {
        let nav = MenuBarItemImageCache.NavigationStateSnapshot(
            isIceBarPresented: true,
            isSearchPresented: true,
            isAppFrontmost: true,
            isSettingsPresented: true,
            settingsNavigationIdentifier: .menuBarLayout,
            isItemHotkeyListExpanded: false,
            prefersAppIcon: true
        )
        let sections = nav.consumerSections(iceBarSection: .hidden)
        #expect(!nav.hasVisibleConsumer)
        #expect(sections.isEmpty)
        let required = selectedTitles(
            availableIdentifiers: ["mail", "calendar"],
            consumerNeedsWholeSection: sections.contains(.hidden),
            globalAttentionNeedsWholeSection: true,
            attentionTriggerIdentifiers: []
        )
        #expect(required == ["mail", "calendar"])
    }

    @Test("Only a foreground expanded hotkey list needs more than the presented bar")
    @MainActor
    func hotkeyListSharesCaptureDemandWithBar() {
        for frontmost in [true, false] {
            for expanded in [true, false] {
                let nav = MenuBarItemImageCache.NavigationStateSnapshot(
                    isIceBarPresented: true,
                    isSearchPresented: false,
                    isAppFrontmost: frontmost,
                    isSettingsPresented: true,
                    settingsNavigationIdentifier: .hotkeys,
                    isItemHotkeyListExpanded: expanded,
                    prefersAppIcon: false
                )
                #expect(nav.hasVisibleConsumer)
                let expected = frontmost && expanded ? MenuBarSection.Name.allCases : [.alwaysHidden]
                #expect(nav.consumerSections(iceBarSection: .alwaysHidden) == expected)
            }
        }
    }

    /// With the pane closed and no consumer, even an explicit request is refused.
    @Test("No consumer with the pane closed does not allow background capture")
    func noConsumerPaneClosedDoesNotAllow() {
        #expect(
            !MenuBarItemImageCache.shouldAllowBackgroundCapture(
                hasVisibleConsumer: false,
                allowBackgroundCapture: true,
                isSettingsPaneOpen: false
            )
        )
    }

    /// Preserves prewarm-on-open.
    @Test("An open settings pane with capture requested allows background capture")
    func paneOpenAndAllowedAllows() {
        #expect(
            MenuBarItemImageCache.shouldAllowBackgroundCapture(
                hasVisibleConsumer: false,
                allowBackgroundCapture: true,
                isSettingsPaneOpen: true
            )
        )
    }

    /// A visible consumer (IceBar, search, etc.) exists: must allow regardless
    /// of the settings-pane state or whether background capture was requested.
    @Test("A visible consumer allows capture regardless of the pane state")
    func visibleConsumerAllowsRegardless() {
        #expect(
            MenuBarItemImageCache.shouldAllowBackgroundCapture(
                hasVisibleConsumer: true,
                allowBackgroundCapture: false,
                isSettingsPaneOpen: false
            )
        )
    }

    /// The pane is open but background capture was not explicitly requested,
    /// and there's no visible consumer: must not allow.
    @Test("An open settings pane without a capture request does not allow it")
    func paneOpenWithoutAllowFlagDoesNotAllow() {
        #expect(
            !MenuBarItemImageCache.shouldAllowBackgroundCapture(
                hasVisibleConsumer: false,
                allowBackgroundCapture: false,
                isSettingsPaneOpen: true
            )
        )
    }

    @Test("Trigger-only attention capture selects watched identifiers")
    func triggerOnlyAttentionCaptureIsNarrow() {
        let required = selectedTitles(
            availableIdentifiers: ["mail", "calendar", "battery"],
            consumerNeedsWholeSection: false,
            globalAttentionNeedsWholeSection: false,
            attentionTriggerIdentifiers: ["calendar", "not-in-section"]
        )

        #expect(required == ["calendar"])
    }

    @Test("Visible demand unions a whole section with trigger demand")
    func visibleConsumerKeepsWholeSection() {
        let required = selectedTitles(
            availableIdentifiers: ["mail", "calendar", "battery"],
            consumerNeedsWholeSection: true,
            globalAttentionNeedsWholeSection: false,
            attentionTriggerIdentifiers: ["calendar"]
        )

        #expect(required == ["mail", "calendar", "battery"])
    }

    @Test("Global attention keeps full concealed-section coverage")
    func globalAttentionKeepsWholeSection() {
        let required = selectedTitles(
            availableIdentifiers: ["mail", "calendar", "battery"],
            consumerNeedsWholeSection: false,
            globalAttentionNeedsWholeSection: true,
            attentionTriggerIdentifiers: []
        )

        #expect(required == ["mail", "calendar", "battery"])
    }
}
