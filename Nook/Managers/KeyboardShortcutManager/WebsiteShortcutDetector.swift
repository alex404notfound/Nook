// Licensed under GPL-3.0. See LICENSE.
//
//  WebsiteShortcutDetector.swift
//  Nook
//
//  Created by AI Assistant on 2025.
//
//  Detects keyboard shortcut conflicts between Nook and websites.
//  Implements the "double-press" system: first press goes to website,
//  second press within 1 second goes to Nook.
//

import Foundation
import AppKit
import WebKit

// MARK: - Website Shortcut Detector

@MainActor
@Observable
class WebsiteShortcutDetector {
    
    // MARK: - Properties
    
    /// Pending shortcut presses waiting for a second press (windowId -> pending info)
    private var pendingShortcuts: [UUID: PendingShortcut] = [:]
    
    /// Cache of detected shortcuts from JS injection (host -> Set of lookup keys)
    private var jsDetectedShortcuts: [String: Set<String>] = [:]
    /// Hosts in the order they were first cached, so the cache can drop its oldest entry.
    private var jsDetectedHostOrder: [String] = []
    
    /// The timeout duration for double-press detection (1 second as specified)
    let conflictTimeout: TimeInterval = 1.0
    
    /// Weak reference to browser manager for notifications
    weak var browserManager: BrowserManager?

    // MARK: - Initialization

    private let instrumentedWebViews = NSHashTable<WKWebView>.weakObjects()
    @ObservationIgnored
    nonisolated(unsafe) private var settingsObserver: NSObjectProtocol?
    private var detectionEnabled = WebsiteShortcutProfile.isFeatureEnabled

    init() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let enabled = WebsiteShortcutProfile.isFeatureEnabled
                guard enabled != self.detectionEnabled else { return }
                self.detectionEnabled = enabled
                self.jsDetectedShortcuts.removeAll()
                self.jsDetectedHostOrder.removeAll()
                self.clearAllPendingShortcuts()
                for webView in self.instrumentedWebViews.allObjects {
                    self.configure(webView: webView)
                }
            }
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func configure(webView: WKWebView) {
        instrumentedWebViews.add(webView)
        let script = WebsiteShortcutProfile.isFeatureEnabled
            ? Self.jsDetectionScript
            : "window.__nookStopShortcutDetection?.();"
        webView.evaluateJavaScript(script, completionHandler: nil)
    }
    
    // MARK: - Public Interface
    
    /// Gives the page receiving this key press the first press of a conflicting shortcut.
    /// `allowPageReports` controls shortcuts reported by the page itself.
    func shouldPassToWebsite(
        _ keyCombination: KeyCombination,
        url: URL,
        windowId: UUID,
        nookActionName: String,
        allowPageReports: Bool
    ) -> Bool {
        guard WebsiteShortcutProfile.isFeatureEnabled, let host = url.host else { return false }

        let profile = WebsiteShortcutProfile.knownProfiles.first { $0.matches(url: url) }
        let websiteShortcutDescription: String?
        if let shortcut = profile?.hasShortcut(matching: keyCombination) {
            websiteShortcutDescription = shortcut.description
        } else if allowPageReports, jsDetectedShortcuts[host]?.contains(keyCombination.lookupKey) == true {
            websiteShortcutDescription = nil
        } else {
            return false
        }

        // Clean up expired entries on-demand instead of polling
        cleanupExpiredPendingShortcuts()

        let now = Date()
        
        // Check if there's already a pending shortcut for this window
        if let pending = pendingShortcuts[windowId],
           pending.keyCombination == keyCombination,
           pending.host == host,
           now.timeIntervalSince(pending.timestamp) <= conflictTimeout {
            // This is the SECOND press within timeout - clear pending and return false
            // so Nook can capture it
            pendingShortcuts.removeValue(forKey: windowId)
            return false
        }
        
        // This is the FIRST press - set pending state and show toast
        let websiteName = profile?.name ?? "Website"
        pendingShortcuts[windowId] = PendingShortcut(
            keyCombination: keyCombination,
            host: host,
            timestamp: now
        )
        
        // Show conflict toast via notification
        let conflictInfo = ShortcutConflictInfo(
            keyCombination: keyCombination,
            websiteName: websiteName,
            websiteShortcutDescription: websiteShortcutDescription,
            nookActionName: nookActionName,
            windowId: windowId
        )
        postConflictNotification(conflictInfo)
        
        return true
    }
    
    /// Check if there's a pending shortcut for the given window
    func hasPendingShortcut(for windowId: UUID) -> Bool {
        cleanupExpiredPendingShortcuts()
        guard let pending = pendingShortcuts[windowId] else { return false }
        return Date().timeIntervalSince(pending.timestamp) <= conflictTimeout
    }
    
    /// Clear pending shortcut for a window (e.g., when switching tabs)
    func clearPendingShortcut(for windowId: UUID) {
        pendingShortcuts.removeValue(forKey: windowId)
    }
    
    /// Clear all pending shortcuts
    func clearAllPendingShortcuts() {
        pendingShortcuts.removeAll()
    }
    
    /// Update JS-detected shortcuts for a URL's host
    /// Called from Tab when JS injection reports detected listeners
    func updateJSDetectedShortcuts(for url: String, shortcuts: Set<String>) {
        guard let host = URL(string: url)?.host else { return }
        // Keyed by host and capped: a single-page app reports under a new URL on every route.
        if jsDetectedShortcuts.updateValue(shortcuts, forKey: host) == nil {
            jsDetectedHostOrder.append(host)
            if jsDetectedHostOrder.count > 200 {
                jsDetectedShortcuts.removeValue(forKey: jsDetectedHostOrder.removeFirst())
            }
        }
    }
    
    // MARK: - Private Methods

    private func cleanupExpiredPendingShortcuts() {
        let now = Date()
        let expiredWindows = pendingShortcuts.filter { now.timeIntervalSince($0.value.timestamp) > 1.5 }
            .map { $0.key }
        
        for windowId in expiredWindows {
            pendingShortcuts.removeValue(forKey: windowId)
        }
    }
    
    private func postConflictNotification(_ info: ShortcutConflictInfo) {
        NotificationCenter.default.post(
            name: .shortcutConflictDetected,
            object: nil,
            userInfo: ["conflictInfo": info]
        )
    }
}

// MARK: - Pending Shortcut

private struct PendingShortcut {
    let keyCombination: KeyCombination
    let host: String
    let timestamp: Date
}

// MARK: - Notification Names

extension Notification.Name {
    /// Posted when a keyboard shortcut conflict is detected
    /// UserInfo contains "conflictInfo": ShortcutConflictInfo
    static let shortcutConflictDetected = Notification.Name("shortcutConflictDetected")
    
    /// Posted when a shortcut conflict toast should be dismissed
    static let shortcutConflictDismissed = Notification.Name("shortcutConflictDismissed")
}

// MARK: - JS Detection Script

extension WebsiteShortcutDetector {
    
    /// Native matching uses key names from keydown listeners. HTML access keys have
    /// different modifiers and never matched, so there is no need to observe the DOM.
    static let jsDetectionScript = #"""
    (function() {
        if (window.__nookShortcutDetectionActive) return;
        window.__nookShortcutDetectionActive = true;
        let active = true;
        const keys = new Set();
        let reportTimer = null;
        function scheduleReport() {
            if (reportTimer !== null) return;
            reportTimer = setTimeout(() => {
                reportTimer = null;
                window.webkit?.messageHandlers?.nookShortcutDetect?.postMessage(Array.from(keys).sort().join(','));
            }, 100);
        }

        const original = EventTarget.prototype.addEventListener;
        function hooked(type, listener, options) {
            if (active && type === 'keydown' && listener) {
                try {
                    const before = keys.size;
                    const matches = listener.toString().matchAll(/(?:e|event)\.key\s*===\s*['"](\w+)['"]/g);
                    for (const match of matches) keys.add(match[1].toLowerCase());
                    if (keys.size !== before) scheduleReport();
                } catch (_) {}
            }
            return original.call(this, type, listener, options);
        }
        EventTarget.prototype.addEventListener = hooked;
        window.__nookStopShortcutDetection = function() {
            window.__nookShortcutDetectionActive = false;
            active = false;
            clearTimeout(reportTimer);
            keys.clear();
            // Preserve wrappers installed by the website after ours.
            if (EventTarget.prototype.addEventListener === hooked) {
                EventTarget.prototype.addEventListener = original;
            }
        };
        // An empty first report clears stale keys cached for this host.
        scheduleReport();
    })();
    """#
}
