//
//  LazyPanelLifecycleTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

@MainActor
@Suite("Lazy menu bar panels", .serialized)
struct LazyPanelLifecycleTests {
    @Test("Checking visibility and dismissing unopened panels leaves them unallocated")
    func idlePanels() throws {
        try withScratchDefaults { _ in
            let manager = MenuBarManager()
            _ = manager.hasVisibleSection
            manager.dismissLayoutEditorPanel()
            manager.dismissAppearanceEditorPanel()
            manager.dismissIceBarPanel()

            #expect(manager.iceBarPanelIfCreated == nil)
            #expect(manager.searchPanelIfCreated == nil)
            #expect(manager.layoutEditorPanelIfCreated == nil)
            #expect(manager.appearanceEditorPanelIfCreated == nil)
        }
    }

    @Test("Each panel is created independently and reused")
    func panelReuse() throws {
        try withScratchDefaults { _ in
            let manager = MenuBarManager()
            let search = manager.searchPanel
            #expect(manager.searchPanelIfCreated === search)
            #expect(manager.searchPanel === search)
            #expect(manager.iceBarPanelIfCreated == nil)
            #expect(manager.layoutEditorPanelIfCreated == nil)
            #expect(manager.appearanceEditorPanelIfCreated == nil)

            let bar = manager.iceBarPanel
            let layout = manager.layoutEditorPanel
            let appearance = manager.appearanceEditorPanel
            #expect(manager.iceBarPanel === bar)
            #expect(manager.layoutEditorPanel === layout)
            #expect(manager.appearanceEditorPanel === appearance)
        }
    }
}
