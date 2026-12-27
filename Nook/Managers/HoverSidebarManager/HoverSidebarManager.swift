// Licensed under GPL-3.0. See LICENSE.
//
//  HoverSidebarManager.swift
//  Nook
//
//  Created by Jonathan Caudill on 2025-09-13.
//

import SwiftUI
import AppKit
import NookDesign
import NookSettings
import NookWeb

/// Manages reveal/hide of the overlay sidebar when the real sidebar is collapsed.
/// Tracks movement in the owning window and uses a global monitor for edge overshoot.
final class HoverSidebarManager: ObservableObject {
    // MARK: - Published State
    @Published private(set) var isOverlayVisible = false

    // MARK: - Configuration
    /// Width inside the window that triggers reveal when hovered.
    private let triggerWidth: CGFloat = 6
    /// Horizontal slack to the left of the window to catch slight overshoot.
    private let overshootSlack: CGFloat = 12
    /// Vertical slack to allow small overshoot above/below the window frame.
    private let verticalSlack: CGFloat = 24

    // MARK: - Dependencies
    private weak var windowState: BrowserWindowState?
    private weak var settings: NookSettingsService?

    // MARK: - Monitors
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var windowObservers: [NSObjectProtocol] = []
    private var refreshPending = false
    private var isActive: Bool = false
    private var isAddressEditing = false
    private var isSiteSettingsOpen = false

    func setAddressEditing(_ editing: Bool) {
        isAddressEditing = editing
        if !editing { scheduleRefresh() }
    }

    /// Keeps the overlay (and the URL bar's Site Settings popover and alert) up while open.
    func setSiteSettingsOpen(_ open: Bool) {
        isSiteSettingsOpen = open
        if !open { scheduleRefresh() }
    }

    // MARK: - Lifecycle
    func start(for windowState: BrowserWindowState, settings: NookSettingsService) {
        guard !isActive else { return }
        self.windowState = windowState
        self.settings = settings
        isActive = true

        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow, window === self.windowState?.window else { return }
                    if name == NSWindow.willCloseNotification {
                        self.stop()
                    } else {
                        // Let the incoming key window (including a sheet) settle first.
                        self.scheduleRefresh()
                    }
                }
            }
            windowObservers.append(token)
        }
        scheduleRefresh()
    }

    private func setMonitoring(_ enabled: Bool) {
        if !enabled {
            if let token = localMonitor { NSEvent.removeMonitor(token); localMonitor = nil }
            if let token = globalMonitor { NSEvent.removeMonitor(token); globalMonitor = nil }
            return
        }
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseUp, .rightMouseUp]) { [weak self] event in
            // SidebarPointerTracking already handles movement over our content.
            MainActor.assumeIsolated {
                if event.type == .mouseMoved, let window = event.window, window === self?.windowState?.window,
                   window.contentLayoutRect.contains(event.locationInWindow) { return }
                self?.scheduleRefresh()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            self?.scheduleRefresh()
        }
    }

    func stop() {
        isActive = false
        isAddressEditing = false
        isSiteSettingsOpen = false
        windowState = nil
        settings = nil
        setMonitoring(false)
        for token in windowObservers { NotificationCenter.default.removeObserver(token) }
        windowObservers.removeAll()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isActive else { return }
            self.isOverlayVisible = false
        }
    }

    deinit { stop() }

    // MARK: - Mouse Logic
    private func scheduleRefresh() {
        guard isActive, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.updateVisibility(at: NSEvent.mouseLocation)
        }
    }

    @MainActor
    func updateVisibility(at mouse: NSPoint) {
        guard isActive, let windowState, !windowState.isSidebarVisible, let window = windowState.window else {
            setMonitoring(false)
            setOverlayVisible(false)
            return
        }
        setMonitoring(window.isKeyWindow)

        if isOverlayVisible, isAddressEditing || isSiteSettingsOpen,
           window.isKeyWindow || window.attachedSheet?.isKeyWindow == true || window.childWindows?.contains(where: \.isKeyWindow) == true {
            return
        }
        let frame = window.frame
        guard window.isKeyWindow, (frame.minY - verticalSlack...frame.maxY + verticalSlack).contains(mouse.y) else {
            setOverlayVisible(false)
            return
        }

        let fromEdge = settings?.sidebarPosition == .right ? frame.maxX - mouse.x : mouse.x - frame.minX
        let inside = isOverlayVisible ? Self.overlayWidth(for: windowState) + NookDesign.Spacing.md : triggerWidth
        setOverlayVisible((-overshootSlack...inside).contains(fromEdge))
    }

    @MainActor
    static func overlayWidth(for windowState: BrowserWindowState) -> CGFloat {
        windowState.sidebarWidth > 0 ? windowState.sidebarWidth : windowState.savedSidebarWidth
    }

    private func setOverlayVisible(_ visible: Bool) {
        guard visible != isOverlayVisible else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            isOverlayVisible = visible
        }
    }
}
