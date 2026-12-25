//
//  UserWindowActivationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Testing
@testable import Thaw

/// Covers the activation policy for windows the user opens (Settings,
/// Permissions, onboarding, search, the Thaw Bar).
///
/// Any switch to .regular, even the 50 ms launch warm-up, makes macOS add
/// Thaw to the Dock's recent apps. With "Show Dock icon while Settings is
/// open" turned off, Thaw has to stay .accessory and only activate.
@Suite("User window activation")
struct UserWindowActivationTests {
    @Test("With the Dock icon on, user windows activate as a regular app")
    func dockIconOnUsesRegular() {
        #expect(AppState.activationPolicyForUserWindow(showDockIconWithSettings: true) == .regular)
    }

    @Test("With the Dock icon off, user windows keep the current policy")
    func dockIconOffKeepsPolicy() {
        #expect(AppState.activationPolicyForUserWindow(showDockIconWithSettings: false) == nil)
    }

    /// Toggling the setting while Settings is open switches the policy right
    /// away instead of waiting for the next window.
    @Test("Changing the setting with a window open picks the matching policy")
    func openWindowPolicyFollowsTheSetting() {
        #expect(AppState.activationPolicyForOpenUserWindows(showDockIconWithSettings: true) == .regular)
        #expect(AppState.activationPolicyForOpenUserWindows(showDockIconWithSettings: false) == .accessory)
    }

    /// Read before General settings load: on the missing-permissions path the
    /// model still holds its default, so a stored opt-out has to come from here.
    @Test("The stored preference wins, and an unwritten one reads as the default")
    func storedPreferenceIsRead() {
        #expect(!AppState.showDockIconWithSettings(storedValue: false))
        #expect(AppState.showDockIconWithSettings(storedValue: true))
        #expect(AppState.showDockIconWithSettings(storedValue: nil) == Defaults.DefaultValue.showDockIconWithSettings)
        #expect(AppState.showDockIconWithSettings(storedValue: "not a bool") == Defaults.DefaultValue.showDockIconWithSettings)
    }

    @Test("The launch warm-up runs only when Thaw may become regular")
    func warmUpFollowsTheSetting() {
        #expect(AppState.warmsUpActivationPolicy(showDockIconWithSettings: true))
        #expect(!AppState.warmsUpActivationPolicy(showDockIconWithSettings: false))
    }

    /// The raw value is the UserDefaults key on disk and in Settings URIs.
    @Test("The setting's stored key name is stable")
    func storedKeyNameIsStable() {
        #expect(Defaults.Key.showDockIconWithSettings.rawValue == "ShowDockIconWithSettings")
    }

    @Test("The shipped default keeps today's behaviour")
    func defaultKeepsTheDockIcon() {
        #expect(Defaults.DefaultValue.showDockIconWithSettings)
    }
}

@MainActor
@Suite("Deferred window actions")
struct WindowActionsTests {
    @Test("Registering a scene at login does not open a window")
    func idleLaunch() {
        let actions = WindowActions()
        var events = [Bool]()
        actions.register(.settings) { events.append($0) }
        #expect(events.isEmpty)
        actions.setVisible(true, for: .settings)
        actions.setVisible(false, for: .settings)
        actions.setVisible(true, for: .settings)
        #expect(events == [true, false, true])
    }

    @Test("Early requests open only their own scene once and can be cancelled")
    func earlyRequest() {
        let actions = WindowActions()
        var events = [Bool]()
        actions.setVisible(true, for: .permissions)
        actions.setVisible(true, for: .permissions)
        actions.setVisible(true, for: .settings)
        actions.setVisible(false, for: .settings)
        actions.register(.settings) { events.append($0) }
        #expect(events.isEmpty)
        actions.register(.permissions) { events.append($0) }
        #expect(events == [true])
    }
}

@MainActor
@Suite("Settings window lifetime")
struct SettingsWindowTrackerTests {
    /// Exercise AppKit's visibility publisher without putting windows on the user's screen.
    private final class Panel: NSPanel {
        private var testVisibility = false

        override var isVisible: Bool { testVisibility }

        func setTestVisibility(_ value: Bool) {
            willChangeValue(forKey: "visible")
            testVisibility = value
            didChangeValue(forKey: "visible")
        }
    }

    private func makePanel() -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        return panel
    }

    @Test("Closing a window releases it even when subscribers and tracker remain alive")
    func releaseAfterClose() {
        let tracker = SettingsWindowTracker()
        var events = [Bool]()
        let observer = tracker.visibility.sink { events.append($0) }
        defer { observer.cancel() }
        weak var retained: NSWindow?
        autoreleasepool {
            let panel = makePanel()
            retained = panel
            tracker.observe(panel)
            panel.setTestVisibility(true)
            panel.setTestVisibility(false)
            panel.close()
        }
        #expect(events == [false, true, false])
        #expect(retained == nil)
        #expect(tracker.window == nil)
    }

    @Test("Detaching resets visibility and only the new window can publish after reopening")
    func detachAndReopen() {
        let tracker = SettingsWindowTracker()
        let first = makePanel()
        let second = makePanel()
        defer {
            first.close()
            second.close()
        }
        tracker.observe(first)
        first.setTestVisibility(true)
        var events = [Bool]()
        let observer = tracker.visibility.sink { events.append($0) }
        defer { observer.cancel() }
        tracker.observe(nil)
        tracker.observe(second)
        second.setTestVisibility(true)
        first.setTestVisibility(false)
        #expect(tracker.window === second)
        #expect(events == [true, false, true])
        second.setTestVisibility(false)
        second.setTestVisibility(true)
        second.setTestVisibility(false)
        #expect(events == [true, false, true, false, true, false])
    }
}
