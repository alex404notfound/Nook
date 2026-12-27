// Licensed under GPL-3.0. See LICENSE.
//
//  PageSession+Navigation.swift
//  Nook
//
//  Navigation delegate and downloads for a PageSession.
//

import OSLog
import SwiftUI
import WebKit
import NookBlocker
import NookTweaks
// MARK: - WKNavigationDelegate
extension PageSession: WKNavigationDelegate {

    // MARK: - Loading Start
    public func webView(
        _ webView: WKWebView,
        didStartProvisionalNavigation navigation: WKNavigation!
    ) {
        loadingState = .didStartProvisionalNavigation
        blockedURL = nil
        // A refresh or redirect the page under the error page starts leaves it up until that commits.
        if nookBeganNavigation { loadError = nil }
        nookBeganNavigation = false
        controller?.tabEvents?.tabPropertiesChanged(self, properties: [.loading])

        if let newURL = webView.url {
            // Only reset for actual URL changes, not just reloads
            if newURL.absoluteString != self.url.absoluteString {
                hasAudioContent = false
                hasPlayingAudio = false
                // Note: isAudioMuted is preserved to maintain user's mute preference
                // Reset sampled domain to force resampling on new page
                if let newDomain = extractDomain(from: newURL),
                   newDomain != lastSampledDomain {
                    lastSampledDomain = nil
                    lastTopBarDomain = nil
                }
                // Update URL but don't persist yet - wait for navigation to complete
                self.url = newURL
            } else {
                self.url = newURL
            }
        }
    }

    // MARK: - Content Committed
    public func webView(
        _ webView: WKWebView,
        didCommit navigation: WKNavigation!
    ) {
        #if os(macOS)
        webView.updateDocsTimerWorkaround()
        #endif
        loadingState = .didCommit
        loadError = nil
        nookBeganNavigation = false
        navigationRewrites = 0
        linkPreview = nil
        pdfLoadStateChanged(webView)
        if let capture = devCapture {
            capture.reset()
            if let url = webView.url, controller?.blocker.isEnabled == true {
                let rules = controller?.blocker.advancedRulesEngine.pageRules(for: url)
                capture.pageRules = rules.map { DevPageRules(procedural: $0.procedural, scriptletCode: $0.scriptlets) }
            }
        }
        // First commit of the process is the launch-to-first-paint mark; later ones no-op.
        LaunchMetrics.markFirstPaint()
        controller?.tabEvents?.tabPropertiesChanged(self, properties: [.loading])
        // A new page gets its dialogs back, and asks again before downloading more than once.
        jsDialogCount = 0
        jsDialogsSuppressed = false
        downloadsThisPage = 0
        moreDownloadsAllowed = nil
        resetTranslation()

        if let newURL = webView.url {
            self.url = newURL
            controller?.pageCommitted(itemID: itemID, url: newURL)
            controller?.sessionDelegate?.navigateAcrossWindows(itemID, to: newURL)
            // At commit, before first paint, so a zoomed site never flashes at 100%.
            controller?.sessionDelegate?.loadZoom(for: itemID)
            // Grant extension access to the committed URL. This is critical for
            // server-side redirects (e.g. appstoreconnect.apple.com → idmsa.apple.com)
            // where decidePolicyFor only granted access to the initial URL, not the
            // redirect target. Without this, content scripts can't inject on the
            // redirected page and chrome.tabs.query() won't return the URL.
            controller?.tabEvents?.grantAccess(to: newURL, for: self)
            controller?.tabEvents?.tabPropertiesChanged(self, properties: [.URL])
        }
    }

    // MARK: - Loading Success
    public func webView(
        _ webView: WKWebView,
        didFinish navigation: WKNavigation!
    ) {
        loadingState = .didFinish
        pdfLoadStateChanged(webView)
        controller?.tabEvents?.tabPropertiesChanged(self, properties: [.loading])

        if let newURL = webView.url {
            self.url = newURL
            // Grant extension access to the final URL after all redirects.
            // decidePolicyFor only grants access to the initial navigation URL;
            // server-side redirects land here with a different URL that needs
            // its own grant for content scripts and chrome.tabs.query().
            controller?.tabEvents?.grantAccess(to: newURL, for: self)
            controller?.tabEvents?.tabPropertiesChanged(self, properties: [.URL])

            // Wake MV3 background workers so they can process the new page
            // (autofill detection, badge count updates, etc.)
            controller?.tabEvents?.wakeBackgroundWorkers(for: self)

            // Extension diagnostics: check content scripts, background worker, and messaging
            #if DEBUG
            controller?.tabEvents?.diagnose(for: webView, url: newURL)
            #endif
            // The final URL after redirects.
            controller?.pageCommitted(itemID: itemID, url: newURL)
            controller?.sessionDelegate?.navigateAcrossWindows(itemID, to: newURL)
            if let settings = controller?.settings { BoostTweaks.runScripts(for: newURL, in: webView, settings: settings) }

            // CHROME WEB STORE INTEGRATION: Inject script after navigation
            injectWebStoreScriptIfNeeded(for: newURL, in: webView)

        }

        // CRITICAL: Update navigation state after back/forward navigation
        updateNavigationStateEnhanced(source: "didFinish")

        webView.evaluateJavaScript("document.title") {
            [weak self] result, error in
            // evaluateJavaScript completion runs on main thread; no dispatch needed
            if let title = result as? String {
                self?.updateTitle(title)

                // Add to profile-aware history after title is updated
                if let currentURL = webView.url {
                    let profile = self?.profile
                    let profileId = profile?.id ?? self?.controller?.sessionDelegate?.currentProfile?.id
                    let isEphemeral = self?.isPrivate == true || self?.isAgentPage == true || profile?.isEphemeral == true
                    self?.controller?.history?.addVisit(
                        url: currentURL,
                        title: title,
                        timestamp: Date(),
                        tabId: self?.id,
                        profileId: profileId,
                        isEphemeral: isEphemeral
                    )
                    self?.schedulePageTextCapture(in: webView, sameDocument: false)
                }
            }
        }

        // Fetch favicon after page loads
        if let currentURL = webView.url {
            requestFavicon(for: currentURL)
        }

        injectPageObservers(into: webView)
        offerTranslationIfNeeded()
        updateNavigationStateEnhanced(source: "didCommit")

        // Trigger background color extraction after page fully loads
        // Wait a bit for rendering to complete
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak webView] in
            guard let self = self, let webView = webView else { return }
            // Only sample if page is still loaded (not navigating away)
            if self.loadingState == .didFinish {
                self.updateBackgroundColor(from: webView)
                // Extract top bar color once per page load (resamples on any navigation)
                self.extractTopBarColor(from: webView)
            }
        }

        // Apply mute state using MuteableWKWebView if the tab was previously muted
        if isAudioMuted {
            setMuted(true)
        }
        
        // Check for OAuth completion and auto-close if needed
        if isOAuthFlow, let currentURL = webView.url {
            checkOAuthCompletion(url: currentURL)
        }
    }

    // MARK: - Loading Failed (after content started loading)
    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        loadingState = .didFail(error)

        updateNavigationStateEnhanced(source: "didFail")
    }

    // MARK: - Address Changed Without a Load

    /// WebKit's own report, after it has the new address. The page script misses the Navigation
    /// API and a pushState made from an extension's world.
    @objc(_webView:navigation:didSameDocumentNavigation:)
    func webView(_ webView: WKWebView, navigation: WKNavigation?, didSameDocumentNavigation type: Int) {
        addressChangedWithoutLoad(in: webView)
    }

    // MARK: - Web Process Crash Recovery
    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        // Reset crash counter if last crash was more than 30 seconds ago (new crash burst)
        if now.timeIntervalSince(lastWebProcessCrashDate) > 30 {
            webProcessCrashCount = 0
        }
        webProcessCrashCount += 1
        lastWebProcessCrashDate = now

        Self.log.error("WebContent process terminated for item \(self.itemID.uuidString, privacy: .public) (crash #\(self.webProcessCrashCount) in window)")
        loadingState = .idle

        // No window shows this tab: unload instead of respawning a process in the background
        // (often the system reclaiming memory). Selecting the tab restores its saved URL.
        if controller?.webViews != nil, webView === primaryWebView {
            var views = controller?.webViews?.allWebViews(for: itemID) ?? []
            views.append(webView)
            if views.allSatisfy({ $0.window == nil }) {
                controller?.unload(itemID)
                return
            }
        }

        // Hard stop after 4 crashes in a 30-second window — the system is in a bad state
        // (e.g., XPC services unavailable after sleep/wake) and retrying is making it worse.
        // Leave the view without a process; Reload (or unloading the tab) tries again.
        // Loading about:blank here would overwrite and persist the tab's real URL.
        guard webProcessCrashCount <= 4 else {
            Self.log.error("Giving up on item \(self.itemID.uuidString, privacy: .public) after \(self.webProcessCrashCount) consecutive crashes")
            return
        }

        // Delay reload with exponential backoff. Immediately reloading spawns a new web process
        // into the same broken XPC state, causing a tight crash loop. The delay gives launchservicesd
        // and other XPC services time to finish restarting after a system wake.
        let delay = Double(webProcessCrashCount) * 2.0 // 2s, 4s, 6s, 8s
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
            // Skip views released or unloaded while waiting.
            guard let self, let webView, (webView.navigationDelegate as AnyObject?) === self else { return }
            // reload() does nothing when the crash happened before any page committed.
            if webView.backForwardList.currentItem == nil || webView.reload() == nil {
                PageSession.loadPage(self.url, in: webView)
            }
        }
    }

    // MARK: - Loading Failed (before content started loading)
    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        loadingState = .didFailProvisionalNavigation(error)
        let attempted = url
        if Self.isBlockedByContentBlocker(error) {
            blockedURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? attempted
        }

        // didStartProvisionalNavigation moved `url` to the attempted URL. A navigation that
        // never commits (download response, Stop, network error) must not become the URL
        // that is persisted and restored; the view still shows the committed page. When a
        // newer navigation superseded this one, isLoading is still true and that one owns `url`.
        if !webView.isLoading, let committed = webView.url, committed != url {
            url = committed
            controller?.tabEvents?.tabPropertiesChanged(self, properties: [.URL])
            controller?.pageCommitted(itemID: itemID, url: committed)
        }
        // A newer load (WebKit's HTTP fallback, a typed address) still running owns the page.
        // A failure with no error page (a cancel) leaves one that is already up.
        if !webView.isLoading {
            if let failure = PageLoadError(error: error, attempted: attempted) { loadError = failure }
            nookBeganNavigation = false
        }

        updateNavigationStateEnhanced(source: "didFailProvisional")
    }

    /// A rewrite stands in for the navigation it cancelled, so it begins from the same side.
    private func loadRewrite(_ url: URL, in webView: WKWebView) {
        let nookBegan = nookBeganNavigation
        webView.load(URLRequest(url: url))
        nookBeganNavigation = nookBegan
    }

    /// WebKitErrorFrameLoadBlockedByContentBlocker, which WebKit keeps private.
    static func isBlockedByContentBlocker(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "WebKitErrorDomain" && error.code == 104
    }

    public func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        // An agent page gets no sign-in dialog over the person's window.
        if !isAgentPage, controller?.sessionDelegate?.handleAuthenticationChallenge(
            challenge,
            for: self,
            completionHandler: completionHandler
        ) == true {
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url {
            #if os(macOS)
            // Popups and extension-backed views can bring their own configuration.
            preferences.preferredContentMode = .desktop
            #endif
            applyProtection(to: preferences, for: url)
        }
        self.webView(webView, decidePolicyFor: navigationAction) { decisionHandler($0, preferences) }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // mailto:, tel: and app schemes go to the system. Only a real click on a link opens one
        // straight away; a scripted `a.click()` is also `.linkActivated`, so the gesture decides.
        // A subframe needs that click too, and everything else asks, one sheet at a time.
        // nook:// is for other apps. A page never triggers it, in any frame.
        if navigationAction.request.url?.scheme?.lowercased() == "nook" {
            decisionHandler(.cancel)
            return
        }
        // A quiet page asks its gate first, in every frame, so nothing it reads can send it to
        // this network. A passed address comes back through here once and goes on.
        if isQuiet, let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", gatePassedURL != url
        {
            guard let gate = navigationGate else { return decisionHandler(.cancel) }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
            Task { @MainActor [weak self] in
                guard let self, await gate(url) else {
                    // WebKit reports no failure for a cancelled policy decision; say so, so a reader waiting on the load stops.
                    if isMainFrame { self?.loadingState = .didFailProvisionalNavigation(URLError(.cancelled)) }
                    return decisionHandler(.cancel)
                }
                self.gatePassedURL = url
                self.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
                self.gatePassedURL = nil
            }
            return
        }
        // The button on one of Look It Up's pages. Its address names a card and goes nowhere;
        // only a person's click on that lookup's own page acts on it.
        if let url = navigationAction.request.url, url.isFileURL, url.fragment != nil, let support = controller?.lookupSupport,
           let card = LookupStore.action(of: url, fromPage: self.url, in: support) {
            decisionHandler(.cancel)
            let clicked = navigationAction.targetFrame?.isMainFrame == true && navigationAction.navigationType == .linkActivated
                && navigationAction.nookIsUserInitiated
            Self.log.info("Lookup card \(card): type \(navigationAction.navigationType.rawValue), gesture \(navigationAction.nookIsUserInitiated), acted \(clicked)")
            if clicked { controller?.sessionDelegate?.lookupAction(card: card, from: self) }
            return
        }
        // The main frame, or no frame yet: a provider may finish in a window it opens.
        if navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url,
           navigationInterceptor?(url) == true {
            decisionHandler(.cancel)
            return
        }
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           !WKWebView.handlesURLScheme(scheme), scheme != "webkit-extension", scheme != "safari-web-extension"
        {
            decisionHandler(.cancel)
            // An agent page never opens another app or asks the person to.
            if isAgentPage { return }
            let gesture = navigationAction.nookIsUserInitiated
            let clicked = gesture && navigationAction.navigationType == .linkActivated
            guard navigationAction.targetFrame?.isMainFrame != false || clicked, canOpenWithSystem(url) else { return }
            if clicked || (gesture && (scheme == "mailto" || scheme == "tel")) {
                openWithSystem(url)
            } else if !externalAppConfirmPending, !jsDialogsSuppressed, let alerts = controller?.alerts {
                externalAppConfirmPending = true
                let message = systemAppName(for: url).map { "Open this link in \($0)?" } ?? "Open this link in another app?"
                // The target frame, not `sourceFrame`, which is nil for loads the app started.
                let host = navigationAction.targetFrame?.securityOrigin.host ?? ""
                alerts.presentConfirm(
                    message: message, host: host.isEmpty ? (webView.url?.host ?? "") : host, over: webView,
                    onSuppress: nextDialogSuppressor()
                ) { [weak self] in
                    self?.externalAppConfirmPending = false
                    if $0 { openWithSystem(url) }
                }
            }
            return
        }

        // A middle click on a web link: the context menu bridge opens its tab, so it must not load here too.
        if navigationAction.nookIsMiddleClickedLink, ["http", "https"].contains(navigationAction.request.url?.scheme?.lowercased()) {
            decisionHandler(.cancel)
            return
        }

        // An extension page's view cannot show a web page, so a link out of one gets a new view.
        if viewExtensionOrigin != nil, webView === primaryWebView, navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
           (navigationAction.request.httpMethod ?? "GET") == "GET"
        {
            decisionHandler(.cancel)
            DispatchQueue.main.async { [weak self] in self?.load(url) }
            return
        }

        if let url = navigationAction.request.url,
            navigationAction.targetFrame?.isMainFrame == true
        {
            devCapture?.markNavigationStart()
            // urlskip= goes past a known redirector; $removeparam restarts without tracking
            // parameters. Either way the replacement comes back through here. Past three
            // rewrites the server is redirecting back to the original (Reddit's /hot/), so let it load.
            let mayRewrite = navigationRewrites < 3
            if mayRewrite, navigationAction.navigationType != .backForward,
               (navigationAction.request.httpMethod ?? "GET") == "GET",
               let replacement = controller?.blocker.urlSkipTarget(for: url, from: self.url, tab: self)
                   ?? (removesTrackingFromLinks ? controller?.blocker.strippedTrackingParams(for: url, tab: self) : nil)
            {
                if let capture = devCapture {
                    let skipped = replacement.host != url.host
                    capture.recordBlock(DevBlockEntry(action: skipped ? .skippedRedirect : .strippedParams,
                                                      url: url.absoluteString, target: replacement.absoluteString))
                }
                navigationRewrites += 1
                decisionHandler(.cancel)
                loadRewrite(replacement, in: webView)
                return
            }

            if mayRewrite, let settings = controller?.settings, let hot = RedditTweaks.hotURL(for: url, settings: settings) {
                navigationRewrites += 1
                decisionHandler(.cancel)
                loadRewrite(hot, in: webView)
                return
            }

            // Grant extension access to this URL BEFORE navigation starts
            // so content scripts can inject at document_start
            controller?.tabEvents?.grantAccess(to: url, for: self)

            // Setup content blocker scripts before navigation starts
            controller?.blocker.setupContentBlockerScripts(for: url, in: webView, tab: self)

            // Inject SponsorBlock script (independent of content blocker)
            controller?.sponsorBlock.injectScriptIfNeeded(for: url, in: webView)
            if let settings = controller?.settings {
                YouTubeTweaks.apply(for: url, in: webView, settings: settings)
                SocialImageTweaks.apply(for: url, in: webView, settings: settings)
                FacebookTweaks.apply(for: url, in: webView, settings: settings)
                RedditTweaks.apply(in: webView, settings: settings)
                if let blocker = controller?.blocker { BoostTweaks.apply(for: url, in: webView, settings: settings, blocker: blocker) }
            }
        }

        // Check for Option+click to trigger Peek for any link. Inside Peek or a mini window
        // the link just loads there.
        if let url = navigationAction.request.url,
            navigationAction.navigationType == .linkActivated,
            isOptionKeyDown, !isDetached
        {

            // Trigger Peek instead of normal navigation
            decisionHandler(.cancel)
            RunLoop.current.perform { [weak self] in
                guard let self else { return }
                self.controller?.sessionDelegate?.presentPeek(url: url, from: self)
            }
            return
        }

        if navigationAction.nookIsUserInitiated, let url = navigationAction.request.url {
            clickedRequestURLs = Array((clickedRequestURLs + [url]).suffix(8))
        }

        if navigationAction.shouldPerformDownload {
            allowDownload(clicked: navigationAction.nookIsUserInitiated, in: webView) { decisionHandler($0 ? .download : .cancel) }
            return
        }

        // Air Traffic Control — route cross-domain navigations to designated spaces.
        // Main frame only: an embedded iframe must not open tabs in another space.
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url {
            var currentHost = self.url.host?.lowercased() ?? ""
            if currentHost.hasPrefix("www.") { currentHost = String(currentHost.dropFirst(4)) }
            var destHost = url.host?.lowercased() ?? ""
            if destHost.hasPrefix("www.") { destHost = String(destHost.dropFirst(4)) }
            if !currentHost.isEmpty && !destHost.isEmpty && currentHost != destHost,
               controller?.siteRouting.applyRoute(url: url, from: self) == true {
                decisionHandler(.cancel)
                return
            }
        }

        // A favorite or pinned tab stays on its site: a clicked link to another site opens in Peek,
        // as its target=_blank links do. Sign-in pages still load here so the login lands in the tab.
        if navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame == true, !isDetached,
           let url = navigationAction.request.url, !OAuthDetector.isLikelyOAuthURL(url),
           shouldRedirectToPeek(url: url)
        {
            decisionHandler(.cancel)
            RunLoop.current.perform { [weak self] in
                guard let self else { return }
                self.controller?.sessionDelegate?.presentPeek(url: url, from: self)
            }
            return
        }

        decisionHandler(.allow)
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let http = navigationResponse.response as? HTTPURLResponse
        let attachment = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") == true
        if attachment || (navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType) {
            // A redirected click loses its URL here and counts as unclicked: the first still goes.
            let url = navigationResponse.response.url
            let clicked = url.map { clickedRequestURLs.contains($0) } ?? false
            if let url { clickedRequestURLs.removeAll { $0 == url } }
            allowDownload(clicked: clicked, in: webView) { decisionHandler($0 ? .download : .cancel) }
            return
        }

        if navigationResponse.isForMainFrame {
            pageAskedNotToStore = http?.value(forHTTPHeaderField: "Cache-Control")?.lowercased().contains("no-store") == true
        }
        decisionHandler(.allow)
    }

    /// A clicked download goes, and so does a page's first. Further ones nobody clicked ask once per
    /// page, so an ad frame or script cannot fill the Downloads folder.
    func allowDownload(clicked: Bool, in webView: WKWebView, _ decide: @escaping (Bool) -> Void) {
        if isQuiet { return decide(false) }
        downloadsThisPage += 1
        if clicked || downloadsThisPage == 1 || moreDownloadsAllowed == true { return decide(true) }
        guard moreDownloadsAllowed == nil, !isAgentPage, let alerts = controller?.alerts else { return decide(false) }
        downloadDecisionsWaiting.append(decide)
        guard downloadDecisionsWaiting.count == 1 else { return }
        let host = webView.url?.host ?? "this page"
        // Holds self until the sheet closes: WebKit throws if a decision handler is never called.
        alerts.presentQuestion(
            "Allow \(host) to download multiple files?",
            detail: "The page is downloading another file you didn't click.",
            allowTitle: "Allow", denyTitle: "Don't Allow", over: webView
        ) { allowed in
            self.moreDownloadsAllowed = allowed
            let waiting = self.downloadDecisionsWaiting
            self.downloadDecisionsWaiting = []
            waiting.forEach { $0(allowed) }
        }
    }

    //MARK: - Downloads
    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        let originalURL = navigationAction.request.url ?? URL(string: "https://example.com")!
        let suggestedFilename = navigationAction.request.url?.lastPathComponent ?? "download"


        controller?.sessionDelegate?.addDownload(
            download, originalURL: originalURL, suggestedFilename: suggestedFilename)
    }

    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        let originalURL = navigationResponse.response.url ?? URL(string: "https://example.com")!
        let suggestedFilename = navigationResponse.response.url?.lastPathComponent ?? "download"


        controller?.sessionDelegate?.addDownload(
            download, originalURL: originalURL, suggestedFilename: suggestedFilename)
    }
}

// MARK: - Page Text for History Search
extension PageSession {
    private static let pageTextWorld = WKContentWorld.world(name: "NookHistoryText")
    /// Nothing from a page with a password field: sign-in and account pages stay out of history.
    private static let pageTextScript = """
        (() => document.querySelector('input[type=password]') ? null
            : [document.title, ((document.body && document.body.innerText) || '').trim().slice(0, 20000)])()
        """

    /// Reads the page's text into history search once it has settled. A same-document
    /// navigation reads again only when the path changed.
    func schedulePageTextCapture(in webView: WKWebView, sameDocument: Bool) {
        guard let url = webView.url, url.scheme == "http" || url.scheme == "https",
              !isPrivate, !isAgentPage, !pageAskedNotToStore,
              controller?.settings.searchPageTextInHistory == true else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (sameDocument ? 1.5 : 1)) { [weak self, weak webView] in
            guard let self, let webView, webView.url == url, !webView.isLoading, !self.isDisplayingPDF,
                  self.profile?.isEphemeral != true, !self.pageAskedNotToStore,
                  self.controller?.settings.searchPageTextInHistory == true else { return }
            if let last = self.lastTextCapture {
                if sameDocument, last.url.host == url.host, last.url.path == url.path { return }
                if !sameDocument, last.url == url, Date().timeIntervalSince(last.at) < 5 { return }
            }
            self.lastTextCapture = (url, Date())
            webView.evaluateJavaScript(Self.pageTextScript, in: nil, in: Self.pageTextWorld) { [weak self] result in
                guard case .success(let value) = result, let parts = value as? [String], parts.count == 2,
                      parts[1].utf16.count >= 100 else { return }
                self?.controller?.history?.recordPageText(url: url, title: parts[0], body: parts[1])
            }
        }
    }
}

private extension WKNavigationAction {
    /// `_isUserInitiated`: true only inside a real user gesture. Without it, nothing counts as one.
    var nookIsUserInitiated: Bool {
        let selector = NSSelectorFromString("_isUserInitiated")
        guard responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method(for: selector), to: Getter.self)(self, selector)
    }
}
