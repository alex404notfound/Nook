// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Managers/BrowserManager/StartupNavigation.swift scripts/tests/StartupNavigationCheck.swift -o /tmp/startup-navigation && /tmp/startup-navigation

import AppKit
import WebKit

/// Hold a load open locally so timeout and cancellation need no network or slow server.
private final class PendingPage: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {}
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

@main
struct StartupNavigationCheck {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(PendingPage(), forURLScheme: "nook-pending")
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 100), configuration: config)
        view.loadHTMLString("<!doctype html><title>First page</title>", baseURL: nil)
        precondition(view.isLoading)
        let loaded = await StartupNavigation.wait(for: view)
        precondition(loaded && !view.isLoading, "A fast page must deliver its completion")
        let idle = await StartupNavigation.wait(for: view, timeout: .zero)
        precondition(idle, "An already loaded page needs no observation")

        view.load(URLRequest(url: URL(string: "nook-pending://fixture/page")!))
        let expired = await StartupNavigation.wait(for: view, timeout: .milliseconds(50))
        precondition(!expired && view.isLoading, "A deadline stops only the waiter")
        let pending = Task { await StartupNavigation.wait(for: view, timeout: .seconds(180)) }
        try await Task.sleep(for: .milliseconds(50))
        pending.cancel()
        let cancelled = await pending.value
        precondition(!cancelled && view.isLoading, "Cancelling must release the waiter promptly")
        view.stopLoading()
    }
}
