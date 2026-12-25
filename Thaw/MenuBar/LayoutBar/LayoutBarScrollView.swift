//
//  LayoutBarScrollView.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import Combine

final class LayoutBarScrollView: NSScrollView {
    private weak var appState: AppState?
    private let section: MenuBarSection.Name
    private var visibilityObserver: AnyCancellable?
    private var savedOffset: CGFloat?

    private var paddingView: LayoutBarPaddingView? {
        documentView as? LayoutBarPaddingView
    }

    init(appState: AppState, section: MenuBarSection.Name) {
        self.appState = appState
        self.section = section

        super.init(frame: .zero)

        self.hasHorizontalScroller = true
        self.hasVerticalScroller = false
        self.verticalScrollElasticity = .none
        self.autohidesScrollers = true
        self.drawsBackground = false
        self.translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityObserver = window?.publisher(for: \.isVisible)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                setEditorVisible(window?.isVisible == true)
            }
        if window == nil {
            setEditorVisible(false)
        }
    }

    /// SwiftUI can keep the Settings window alive after it closes. Release the
    /// item views and their subscriptions to the live cache while hidden.
    func setEditorVisible(_ visible: Bool) {
        guard visible else {
            if let paddingView {
                savedOffset = savedOffset ?? paddingView.visibleRect.minX
                documentView = nil
            }
            return
        }
        guard paddingView == nil, let appState else { return }
        let editor = LayoutBarPaddingView(appState: appState, section: section)
        documentView = editor
        NSLayoutConstraint.activate([
            editor.heightAnchor.constraint(equalTo: contentView.heightAnchor),
            editor.widthAnchor.constraint(greaterThanOrEqualTo: contentView.widthAnchor),
            editor.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])
    }

    override func layout() {
        super.layout()
        // The first cache delivery populates the row asynchronously.
        guard let savedOffset, let paddingView, !paddingView.arrangedViews.isEmpty else { return }
        self.savedOffset = nil
        // The clip view lays out after its parent and would undo a synchronous scroll.
        Task { @MainActor [weak paddingView] in
            paddingView?.scroll(CGPoint(x: savedOffset, y: 0))
        }
    }

    override func accessibilityChildren() -> [Any]? {
        paddingView?.arrangedViews ?? []
    }
}
