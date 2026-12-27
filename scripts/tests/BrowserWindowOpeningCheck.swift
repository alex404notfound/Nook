// Licensed under GPL-3.0. See LICENSE.
// Run with: python3 scripts/tests/check-browser-windows.py build-prototype
// Links the actual Debug app module and runs in a disposable app bundle and data directory.

import AppKit
import NookSettings
import NookWeb
import WebKit
@testable import Nook

private final class WindowCheckApplication: NSApplication {
    // Tests run without activating this process or taking focus from an open app.
    weak var fixtureKeyWindow: NSWindow?
    override var keyWindow: NSWindow? { fixtureKeyWindow ?? super.keyWindow }
}

@main
struct BrowserWindowOpeningCheck {
    @MainActor
    static func main() async throws {
        precondition(Bundle.main.bundleIdentifier?.hasPrefix("com.nook.window-check.") == true,
                     "Run through check-browser-windows.py to isolate application data")

        let app = WindowCheckApplication.shared as! WindowCheckApplication
        let settings = NookSettingsService()
        let registry = WindowRegistry()
        let manager = BrowserManager(settings: settings, windowRegistry: registry)
        let coordinator = WebViewCoordinator()
        let aiConfig = AIConfigService()
        let ai = AIService(configService: aiConfig)
        let shortcuts = KeyboardShortcutManager()
        let mcp = MCPManager()
        let organizer = TabOrganizerManager()
        var registrations: [UUID: Int] = [:]

        precondition(settings.externalLinksInMiniWindow, "New and upgrading users default to mini windows")
        settings.externalLinksInMiniWindow = false
        precondition(!NookSettingsService().externalLinksInMiniWindow, "The external-link preference must persist")
        settings.externalLinksInMiniWindow = true

        app.setActivationPolicy(.prohibited)
        manager.webViewCoordinator = coordinator
        manager.aiConfigService = aiConfig
        manager.aiService = ai
        manager.keyboardShortcutManager = shortcuts
        manager.mcpManager = mcp
        manager.tabOrganizerManager = organizer
        registry.onWindowRegister = { window in
            registrations[window.id, default: 0] += 1
            manager.setupWindowState(window)
        }
        registry.onWindowClose = { id in
            manager.cancelStartupWarming(for: id)
            if let window = registry.windows[id] {
                manager.tabs.detach(window: window)
            }
        }
        registry.onActiveWindowChange = { manager.setActiveWindowState($0) }

        func closeBrowserWindows() {
            for window in registry.allWindows {
                window.window?.close()
                registry.unregister(window.id)
            }
        }

        let first = manager.openBrowserWindow()!

        precondition(registry.activeWindow === first)
        precondition(first.window != nil && first.spaceID != nil, "The returned window must be ready immediately")
        precondition(manager.openBrowserWindow() === first, "Consecutive requests must share one window")
        registry.activeWindowId = nil
        precondition(manager.openBrowserWindow() === first, "Reuse a registered window before its focus notification arrives")
        registry.register(first)
        precondition(registrations[first.id] == 1, "SwiftUI must not run setup a second time")

        let second = manager.createNewWindow()!

        precondition(second !== first && registry.windows.count == 2, "An explicit new-window request must stay distinct")
        precondition(second.window != nil && second.spaceID != nil)
        precondition(first.window?.tabbingMode == .disallowed && second.window?.tabbingMode == .disallowed,
                     "Browser windows must not participate in macOS native window tabs")
        precondition(manager.openBrowserWindow() === second)

        // Allow SwiftUI onAppear and focus notifications to run, then check registration again.
        try await Task.sleep(for: .milliseconds(200))
        precondition(registrations[first.id] == 1 && registrations[second.id] == 1)
        await checkShortcutRouting(in: manager, app: app, key: first, other: second)
        checkWebsiteShortcutScope()
        print("Keyboard shortcut checks passed for window focus, scrolling, page ownership, and website conflicts")
        closeBrowserWindows()

        settings.externalLinksInMiniWindow = false

        let a = URL(string: "about:blank#first")!
        let b = URL(string: "about:blank#second")!

        manager.presentExternalURL(a)
        manager.presentExternalURL(b)

        let reused = registry.activeWindow!
        let opened = manager.tabs.tree.items.values.filter { $0.url == a || $0.url == b }

        precondition(registry.windows.count == 1 && opened.count == 2, "A burst of external links must open once each in one window")
        precondition(reused.window != nil && reused.spaceID != nil)
        let pendingLayout = reused.window!.contentView!
        closeBrowserWindows()
        // A fast close can beat SwiftUI's first layout and the queued key-window notification.
        pendingLayout.layoutSubtreeIfNeeded()
        registry.setActive(reused)
        precondition(registrations[reused.id] == 1, "A late appearance must not register a closed window again")
        precondition(registry.windows.isEmpty && registry.activeWindowId == nil, "Late focus must not revive a closed window")

        // Mini-window promotion uses the same path, including when every browser window is closed.
        settings.externalLinksInMiniWindow = true
        manager.presentExternalURL(URL(string: "about:blank#mini")!)
        precondition(registry.windows.isEmpty)

        let mini = app.windows.compactMap { $0 as? MiniBrowserWindow }.first!

        mini.openInSpaceAction!()
        precondition(registry.windows.count == 1)
        precondition(manager.tabs.tree.items.values.contains { $0.url?.fragment == "mini" })
        closeBrowserWindows()

        // The button's named Space stays the destination after the source window switches Spaces.
        let source = manager.createNewWindow()!
        let firstSpace = manager.tabs.orderedSpaces.first!.id
        let originalSpace = manager.tabs.createSpace(name: "Work", icon: "briefcase", accentHex: "#777777", after: firstSpace)!
        let originalSpaceName = manager.tabs.space(originalSpace)!.name
        let otherSpace = manager.tabs.createSpace(name: "Personal", icon: "house", accentHex: "#777777", after: originalSpace)!
        let stickyURL = URL(string: "about:blank#sticky-space")!

        precondition(originalSpace != manager.tabs.orderedSpaces.first!.id,
                     "The captured Space must differ from the first Space to detect an incorrect fallback")
        manager.tabs.setSpace(originalSpace, in: source)
        manager.externalMiniWindowManager.present(url: stickyURL)

        let stickyMini = app.windows.compactMap { $0 as? MiniBrowserWindow }.first { $0.isVisible }!
        let openItem = stickyMini.toolbar!.items.first { $0.itemIdentifier.rawValue == "com.nook.miniwindow.openInSpace" }!

        precondition(openItem.title == "Open in \(originalSpaceName)")
        manager.tabs.setSpace(otherSpace, in: source)
        precondition(source.spaceID == otherSpace)
        precondition(openItem.title == "Open in \(originalSpaceName)")
        stickyMini.openInSpaceAction!()

        let stickyTabs = manager.tabs.tree.items.values.filter { $0.url == stickyURL }

        precondition(registry.activeWindow === source && source.spaceID == originalSpace)
        precondition(stickyTabs.count == 1 && manager.tabs.spaceID(of: stickyTabs[0].id) == originalSpace,
                     "The mini page must open in the Space named by its button, even after the source window switches")
        try await Task.sleep(for: .milliseconds(200))
        closeBrowserWindows()

        // Matching external links must still route when no regular window exists, even with mini enabled.
        let target = manager.tabs.orderedSpaces.first!.id
        let routedURL = URL(string: "https://window-check.invalid/routed")!

        settings.siteRoutingRules = [SiteRoutingRule(domain: "window-check.invalid", targetSpaceId: target)]
        manager.presentExternalURL(routedURL)
        try await Task.sleep(for: .milliseconds(200))
        precondition(registry.windows.count == 1)
        precondition(registry.activeWindow?.spaceID == target)
        precondition(manager.tabs.tree.items.values.filter { $0.url == routedURL }.count == 1)
        closeBrowserWindows()

        let olderRegular = manager.createNewWindow()!
        let newerRegular = manager.createNewWindow()!

        registry.setActive(olderRegular)
        manager.createIncognitoWindow()

        let privateWindow = registry.activeWindow!
        let externalURL = URL(string: "about:blank#outside-private")!

        precondition(privateWindow.isIncognito)
        precondition(manager.openBrowserWindow() === olderRegular, "General window opening always selects a regular window")
        registry.setActive(privateWindow)
        settings.externalLinksInMiniWindow = false
        manager.presentExternalURL(externalURL)
        precondition(registry.windows.count == 3)
        precondition(registry.activeWindow === olderRegular, "Use activation order, not window creation order")
        precondition(privateWindow.privateTree?.items.values.contains { $0.url == externalURL } != true)

        try await Task.sleep(for: .milliseconds(200))
        olderRegular.window?.close()
        registry.unregister(olderRegular.id)
        registry.setActive(privateWindow)
        manager.presentExternalURL(URL(string: "about:blank#after-close")!)
        precondition(registry.activeWindow === newerRegular, "Closing the last-used regular window reveals the previous one")
        newerRegular.window?.close()
        registry.unregister(newerRegular.id)
        registry.setActive(privateWindow)
        manager.presentExternalURL(URL(string: "about:blank#only-private")!)
        precondition(registry.windows.count == 2 && registry.activeWindow?.isIncognito == false,
                     "Only-private sessions need one new regular window")
        try await Task.sleep(for: .milliseconds(200))
        closeBrowserWindows()

        // A matching routing rule also leaves the private window untouched.
        manager.createIncognitoWindow()
        settings.externalLinksInMiniWindow = true
        manager.presentExternalURL(routedURL)
        try await Task.sleep(for: .milliseconds(200))
        precondition(registry.windows.count == 2 && registry.activeWindow?.isIncognito == false)
        precondition(registry.activeWindow?.spaceID == target)
        precondition(registrations.values.allSatisfy { $0 == 1 })
        closeBrowserWindows()

        // A link from another app skips a focused private window in mini-window mode too.
        let privateSource = manager.createIncognitoWindow()!
        let privateURL = URL(string: "about:blank#mini-outside-private")!

        manager.presentExternalURL(privateURL)

        let privateMini = app.windows.compactMap { $0 as? MiniBrowserWindow }.first { $0.isVisible }!

        privateMini.openInSpaceAction!()
        precondition(registry.activeWindow?.isIncognito == false)
        precondition(privateSource.privateTree?.items.values.contains { $0.url == privateURL } != true)
        precondition(manager.tabs.tree.items.values.contains { $0.url == privateURL })
        try await Task.sleep(for: .milliseconds(200))
        closeBrowserWindows()

        // Save two distinct windows, then load the same state through a fresh manager.
        let savedFirst = manager.createNewWindow()!
        let savedSecond = manager.createNewWindow()!
        let firstFrame = NSRect(x: 120, y: 130, width: 800, height: 600)
        let secondFrame = NSRect(x: 180, y: 190, width: 900, height: 650)

        try await Task.sleep(for: .milliseconds(200))
        savedFirst.window!.setFrame(firstFrame, display: false)
        savedSecond.window!.setFrame(secondFrame, display: false)
        manager.tabs.flushSync()
        closeBrowserWindows()

        let restoredRegistry = WindowRegistry()
        let restored = BrowserManager(settings: settings, windowRegistry: restoredRegistry)

        restored.webViewCoordinator = coordinator
        restored.aiConfigService = aiConfig
        restored.aiService = ai
        restored.keyboardShortcutManager = shortcuts
        restored.mcpManager = mcp
        restored.tabOrganizerManager = organizer
        restoredRegistry.onWindowRegister = { restored.setupWindowState($0) }
        restoredRegistry.onActiveWindowChange = { restored.setActiveWindowState($0) }

        let restoredFirst = restored.openBrowserWindow()!

        precondition(restoredRegistry.windows.count == 2, "Each saved window must be restored exactly once")
        precondition(restoredRegistry.allWindows.allSatisfy { $0.spaceID != nil && $0.window != nil })
        precondition(restored.openBrowserWindow() === restoredFirst)
        // Frame restoration takes two main-queue hops after AppKit's own layout.
        let expectedFrames = Set([NSStringFromRect(firstFrame), NSStringFromRect(secondFrame)])
        func restoredFrames() -> Set<String> {
            Set(restoredRegistry.allWindows.map { NSStringFromRect($0.window!.frame) })
        }
        for _ in 0..<100 {
            if restoredFrames() == expectedFrames { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        precondition(restoredFrames() == expectedFrames, "Unexpected restored frames \(restoredFrames())")
        let restoredSecond = restoredRegistry.allWindows.first { $0 !== restoredFirst }!
        try await checkBackgroundPageAndSplit(restored, first: restoredFirst, second: restoredSecond)
        restored.tabs.flushSync()

        for window in restoredRegistry.allWindows {
            window.window?.close()
            restoredRegistry.unregister(window.id)
        }

        try await checkPageTools()
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        print("Browser window opening checks passed: readiness, reuse, distinct windows, registration, shortcut routing, external bursts, mini promotion, routing, private exclusion, regular-window recency, and saved-window restoration")
        exit(0)
    }

    @MainActor
    private static func checkShortcutRouting(
        in manager: BrowserManager, app: WindowCheckApplication, key: BrowserWindowState, other: BrowserWindowState
    ) async {
        let shortcuts = manager.keyboardShortcutManager!
        shortcuts.setBrowserManager(manager)
        let registry = manager.windowRegistry!
        let tabs = manager.tabs
        let nativeKey = key.window!
        let nativeOther = other.window!
        let keyURL = URL(string: "about:blank#shortcut-key")!
        let otherURL = URL(string: "about:blank#shortcut-other")!
        let keyTab = tabs.open(url: keyURL, in: key, placement: .newTab)!
        let otherTab = tabs.open(url: otherURL, in: other, placement: .newTab)!
        let previousKeyPalette = key.commandPalette
        let previousOtherPalette = other.commandPalette
        let keyPalette = CommandPalette()
        let otherPalette = CommandPalette()
        key.commandPalette = keyPalette
        other.commandPalette = otherPalette
        defer {
            app.fixtureKeyWindow = nil
            key.commandPalette = previousKeyPalette
            other.commandPalette = previousOtherPalette
            tabs.close(otherTab)
        }

        func command(_ key: String, code: UInt16) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nativeKey.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            )!
        }

        func drainActions() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        let address = command("l", code: 37)
        let close = command("w", code: 13)
        app.fixtureKeyWindow = nativeKey
        registry.setActive(other)
        precondition(NSApp.keyWindow === nativeKey && registry.activeWindow === other)
        precondition(shortcuts.executeShortcut(address))
        await drainActions()
        precondition(keyPalette.isVisible && !otherPalette.isVisible,
                     "Command-L opens the key window's palette when the registry still identifies another window")
        precondition(keyPalette.prefilledText == keyURL.absoluteString && keyPalette.shouldNavigateCurrentTab)
        let firstOpen = keyPalette.openRequest
        precondition(shortcuts.executeShortcut(address))
        await drainActions()
        precondition(keyPalette.openRequest == firstOpen + 1,
                     "Another Command-L must request focus even when the palette and URL are unchanged")
        keyPalette.close()

        precondition(shortcuts.executeShortcut(close))
        app.fixtureKeyWindow = nativeOther
        await drainActions()
        precondition(tabs.item(keyTab) != nil && tabs.item(otherTab) != nil,
                     "A window switch cancels a close that has not yet executed")

        app.fixtureKeyWindow = nativeKey
        registry.setActive(other)
        precondition(shortcuts.executeShortcut(close))
        await drainActions()
        precondition(tabs.item(keyTab) == nil && other.selectedItemID == otherTab,
                     "Command-W closes the key window's selected tab when the registry still identifies another window")

        tabs.select(otherTab, in: key)
        tabs.takeControl(otherTab, in: other)
        precondition(tabs.isPageShownElsewhere(otherTab, from: key))
        precondition(shortcuts.executeShortcut(close))
        await drainActions()
        precondition(tabs.item(otherTab) != nil && other.selectedItemID == otherTab,
                     "Command-W on a placeholder must preserve the tab in the window that shows its live page")

        precondition(shortcuts.executeShortcut(address))
        await drainActions()
        precondition(keyPalette.isVisible && keyPalette.prefilledText.isEmpty && !keyPalette.shouldNavigateCurrentTab,
                     "Command-L on a placeholder opens an empty palette without targeting the page in the other window")
        keyPalette.close()

        let firstForeground = tabs.open(url: keyURL, in: key, placement: .newTab)!
        shortcuts.noteScroll(in: nil)
        precondition(shortcuts.executeShortcut(close, pointerWindowNumber: nativeOther.windowNumber))
        await drainActions()
        precondition(tabs.item(firstForeground) == nil && other.selectedItemID == otherTab,
                     "Command-W uses the key window when the pointer only hovers over another window")

        let secondForeground = tabs.open(url: keyURL, in: key, placement: .newTab)!
        shortcuts.noteScroll(in: nativeOther)
        precondition(shortcuts.executeShortcut(close, pointerWindowNumber: nativeKey.windowNumber))
        await drainActions()
        precondition(tabs.item(secondForeground) == nil && other.selectedItemID == otherTab,
                     "Command-W uses the key window once the pointer leaves the scrolled window")

        let foregroundTab = tabs.open(url: keyURL, in: key, placement: .newTab)!
        let scrollSpace = tabs.createSpace(name: "Scroll Check", icon: "square", accentHex: "#777777", after: other.spaceID)!
        defer {
            tabs.close(foregroundTab)
            tabs.deleteSpace(scrollSpace)
            shortcuts.noteScroll(in: nil)
        }
        tabs.setSpace(scrollSpace, in: other)
        let backgroundTab = tabs.open(url: otherURL, in: other, placement: .newTab)!
        shortcuts.noteScroll(in: nativeOther)
        precondition(shortcuts.executeShortcut(address, pointerWindowNumber: nativeOther.windowNumber))
        await drainActions()
        precondition(keyPalette.isVisible && !otherPalette.isVisible,
                     "Scrolling a background window does not change the target of Command-L")
        keyPalette.close()

        let replacement = tabs.open(url: keyURL, in: other, placement: .background)!
        shortcuts.noteScroll(in: nativeOther)
        precondition(shortcuts.executeShortcut(close, pointerWindowNumber: nativeOther.windowNumber))
        tabs.select(replacement, in: other)
        await drainActions()
        precondition(tabs.item(backgroundTab) != nil && tabs.item(replacement) != nil,
                     "A queued background close does not retarget when the scrolled window changes tabs")
        tabs.close(replacement)
        tabs.select(backgroundTab, in: other)

        shortcuts.noteScroll(in: nativeOther)
        precondition(shortcuts.executeShortcut(close, pointerWindowNumber: nativeOther.windowNumber))
        await drainActions()
        precondition(tabs.item(backgroundTab) == nil && key.selectedItemID == foregroundTab,
                     "Command-W closes the tab under the pointer after scrolling its window")
        precondition(NSApp.keyWindow === nativeKey && registry.activeWindow === key,
                     "Closing a tab in the scrolled window must preserve keyboard focus")

        precondition(other.selectedItemID == nil, "The scrolled window should now be showing an empty space")
        shortcuts.noteScroll(in: nativeOther)
        precondition(shortcuts.executeShortcut(close, pointerWindowNumber: nativeOther.windowNumber))
        await drainActions()
        precondition(registry.windows[other.id] === other && key.selectedItemID == foregroundTab,
                     "Command-W over an empty scrolled window leaves both windows open")
    }

    @MainActor
    private static func checkWebsiteShortcutScope() {
        let detector = WebsiteShortcutDetector()
        let combo = KeyCombination(key: "l", modifiers: [.command])
        let window = UUID()
        let notion = URL(string: "https://www.notion.so/page")!
        let other = URL(string: "https://example.com/page")!

        func yields(to url: URL) -> Bool {
            detector.shouldPassToWebsite(
                combo, url: url, windowId: window, nookActionName: ShortcutAction.focusAddressBar.displayName,
                allowPageReports: false
            )
        }

        precondition(yields(to: notion) && !yields(to: notion),
                     "The first Command-L goes to Notion and the second goes to Nook")
        precondition(yields(to: notion) && !yields(to: other),
                     "A conflicting press on Notion cannot make another page claim Command-L")
    }

    @MainActor
    private static func checkBackgroundPageAndSplit(
        _ manager: BrowserManager, first: BrowserWindowState, second: BrowserWindowState
    ) async throws {
        let tabs = manager.tabs
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).html")
        defer { try? FileManager.default.removeItem(at: file) }
        try """
            <!doctype html><title>Layout check</title>
            <script>
            window.desktopAtStart = innerWidth >= 768 && innerHeight > 0 &&
                !matchMedia('(max-width: 767px)').matches &&
                navigator.userAgent.includes('Macintosh') && navigator.platform.startsWith('Mac') &&
                navigator.maxTouchPoints === 0;
            </script>
            """.write(to: file, atomically: true, encoding: .utf8)
        let left = tabs.open(url: file, in: first, placement: .background)!
        let primary = tabs.ensureSession(for: left)!
        manager.compositorManager.load(primary)
        do {
            let view = primary.webView!
            let loaded = await StartupNavigation.wait(for: view)
            precondition(loaded && view.window == nil, "The fixture must finish before being mounted")
            let desktop = try await view.evaluateJavaScript("window.desktopAtStart") as? Bool
            precondition(desktop == true && view.configuration.defaultWebpagePreferences.preferredContentMode == .desktop,
                         "An offscreen page must start with a desktop viewport and Mac identity")
        }

        let right = tabs.open(url: URL(string: "about:blank#right")!, in: first, placement: .background)!
        tabs.select(left, in: first)
        manager.splitManager.enterSplit(with: right, in: first)
        let secondary = tabs.session(for: right)!
        precondition(tabs.isOnScreen(left) && tabs.isOnScreen(right))
        let saved = first.split
        let other = tabs.open(url: URL(string: "about:blank#other")!, in: first, placement: .newTab)!
        precondition(saved != nil && first.split == saved && first.selectedItemID == other)
        precondition(!tabs.isOnScreen(left) && !tabs.isOnScreen(right))
        precondition(manager.compositorManager.canUnloadInactive(primary))
        precondition(manager.compositorManager.canUnloadInactive(secondary))

        let previous = second.selectedItemID!
        tabs.select(left, in: second)
        precondition(!manager.compositorManager.canUnloadInactive(primary))
        tabs.unloadAllHidden()
        precondition(!primary.isUnloaded && secondary.isUnloaded, "Only the pane visible elsewhere is protected")
        tabs.select(previous, in: second)
        tabs.unloadAllHidden()
        precondition(primary.isUnloaded && first.split == saved, "Unloading must preserve the pair")

        tabs.select(left, in: first)
        for _ in 0..<100 {
            if primary.webView?.window === first.window && secondary.webView?.window === first.window { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(first.window != nil && primary.webView?.window === first.window && secondary.webView?.window === first.window,
                     "Selecting either pane restores both pages")
    }

    @MainActor
    private static func checkPageTools() async throws {
        final class Reports: NSObject, WKScriptMessageHandler {
            var keys: [String] = []
            func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
                keys.append(message.body as! String)
            }
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let reports = Reports()
        config.userContentController.add(reports, name: "nookShortcutDetect")
        let view = WKWebView(frame: FocusableWKWebView.initialPageFrame, configuration: config)
        let windowID = UUID()
        let session = PageSession(itemID: UUID(), url: URL(string: "about:blank")!, title: "Test",
                                  isPrivate: true, controller: nil)
        session.assignWebView(view, toWindow: windowID)
        view.loadHTMLString("""
            <!doctype html><style>/* nook */</style><body>
            <span class="nook-find-highlight" accesskey="x">Nook.$</span>
            <p style="margin-top:2000px">nook.$</p>
            <script>window.originalNode = document.querySelector('span').firstChild;</script>
            """, baseURL: nil)
        let ready = await StartupNavigation.wait(for: view)
        precondition(ready)
        _ = try await view.evaluateJavaScript(WebsiteShortcutDetector.jsDetectionScript + """
            document.addEventListener('keydown', e => e.key === 'K');
            document.addEventListener('keydown', event => event.key === 'k');
            """)

        let find = FindManager()
        find.showFindBar(for: session, in: windowID)
        for text in ["n", "no", "nook", "nook.$"] { find.search(for: text) }
        for _ in 0..<200 where find.isSearching { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!find.isSearching && find.matchCount == 2 && find.currentMatchIndex == 1)
        let intact = try await view.evaluateJavaScript("""
            originalNode === document.querySelector('span').firstChild &&
            CSS.highlights.get('nook-find')?.size === 2 && CSS.highlights.get('nook-current')?.size === 1 &&
            typeof window.findState === 'undefined'
            """) as? Bool
        precondition(intact == true, "Literal matches must preserve page nodes and isolate the search state")
        find.findNext()
        for _ in 0..<200 where find.currentMatchIndex != 2 { try await Task.sleep(for: .milliseconds(10)) }
        let scrolled = try await view.evaluateJavaScript("scrollY > 0") as? Bool
        precondition(find.currentMatchIndex == 2 && scrolled == true)
        find.findNext()
        for _ in 0..<200 where find.currentMatchIndex != 1 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(find.currentMatchIndex == 1)
        find.findPrevious()
        for _ in 0..<200 where find.currentMatchIndex != 2 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(find.currentMatchIndex == 2)
        find.search(for: "pending")
        find.hideFindBar()
        find.showFindBar(for: session, in: windowID)
        find.search(for: "Nook")
        find.findNext() // Return during the debounce interval
        try await Task.sleep(for: .milliseconds(300))
        precondition(find.matchCount == 2 && find.currentMatchIndex == 1 && find.searchText == "Nook")
        find.hideFindBar()
        let cleanupCheck = """
            !CSS.highlights.has('nook-current') && !CSS.highlights.has('nook-find') &&
            document.adoptedStyleSheets.length === 0 && originalNode.isConnected
            """
        var cleared = false
        // Hiding the find bar schedules cleanup in a separate WebKit content world.
        for _ in 0..<100 {
            cleared = try await view.evaluateJavaScript(cleanupCheck) as? Bool == true
            if cleared { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(cleared)
        precondition(reports.keys == ["k"], "Only new keydown keys should be reported")
        _ = try await view.evaluateJavaScript("""
            window.__nookStopShortcutDetection();
            document.addEventListener('keydown', e => e.key === 'z');
            """)
        try await Task.sleep(for: .milliseconds(200))
        precondition(reports.keys == ["k"])
        print("Page tools passed including literal search, scrolling, wrap, clear, reopen and shortcut detection")
    }
}
