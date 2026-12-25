//
//  IceWindow.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import SwiftUI

// MARK: - IceWindow

/// A custom scene representing one of Ice's windows.
struct IceWindow<Content: View>: Scene {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    let id: IceWindowIdentifier

    let appState: AppState

    @ViewBuilder let content: () -> Content

    var body: some Scene {
        Window(id.titleKey, id: id.rawValue) {
            content().onWindowChange { window in
                window?.collectionBehavior.insert(.moveToActiveSpace)
                if id == .settings {
                    appState.settingsWindow.observe(window)
                }
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .once {
            // Capture the scene's live actions without opening either window at login.
            appState.windowActions.register(id) { [openWindow, dismissWindow, id] visible in
                if visible {
                    openWindow(id: id)
                } else {
                    dismissWindow(id: id)
                }
            }
        }
    }
}

/// Replay visibility to late subscribers without keeping the last Settings
/// window and its SwiftUI content alive for the lifetime of the app.
@MainActor
final class SettingsWindowTracker {
    private(set) weak var window: NSWindow?
    private let isVisible = CurrentValueSubject<Bool, Never>(false)
    private var observation: AnyCancellable?

    var visibility: some Publisher<Bool, Never> {
        isVisible.removeDuplicates()
    }

    func observe(_ window: NSWindow?) {
        self.window = window
        observation = window?.publisher(for: \.isVisible)
            .sink { [isVisible] in isVisible.send($0) }
        if window == nil {
            isVisible.send(false)
        }
    }
}

/// A permission request can arrive before SwiftUI has registered its scene.
/// Only the last requested visibility matters until the action is available.
@MainActor
final class WindowActions {
    private var actions: [IceWindowIdentifier: (Bool) -> Void] = [:]
    private var pending = Set<IceWindowIdentifier>()

    func register(_ id: IceWindowIdentifier, action: @escaping (Bool) -> Void) {
        actions[id] = action
        if pending.remove(id) != nil {
            action(true)
        }
    }

    func setVisible(_ visible: Bool, for id: IceWindowIdentifier) {
        if let action = actions[id] {
            action(visible)
        } else if visible {
            pending.insert(id)
        } else {
            pending.remove(id)
        }
    }
}

// MARK: - IceWindowIdentifier

/// Identifiers for Ice's windows.
enum IceWindowIdentifier: String, CustomStringConvertible {
    case settings = "SettingsWindow"

    case permissions = "PermissionsWindow"

    /// The non-localized title of the corresponding window.
    ///
    /// Use titleKey to get the localized title.
    var titleString: String {
        switch self {
        case .settings: "\(Constants.displayName)"
        case .permissions: "Permissions"
        }
    }

    /// The localized title of the corresponding window.
    ///
    /// Use titleString to get the non-localized title.
    var titleKey: LocalizedStringKey {
        LocalizedStringKey(titleString)
    }

    var description: String {
        rawValue
    }
}

// MARK: - OpenWindowAction

extension OpenWindowAction {
    func callAsFunction(id: IceWindowIdentifier) {
        callAsFunction(id: id.rawValue)
    }
}

// MARK: - DismissWindowAction

extension DismissWindowAction {
    func callAsFunction(id: IceWindowIdentifier) {
        callAsFunction(id: id.rawValue)
    }
}
