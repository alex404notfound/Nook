// Licensed under GPL-3.0. See LICENSE.
//
// From Packages/NookWeb:
// swiftc Sources/NookWeb/DocsTimerWorkaround+macOS.swift Checks/DocsTimerCheck.swift -o /tmp/DocsTimerCheck && /tmp/DocsTimerCheck

import AppKit
import WebKit

@main @MainActor
final class DocsTimerCheck: NSObject, WKNavigationDelegate {
    private var loaded = false

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        webView.updateDocsTimerWorkaround()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
    }

    // Local HTML only. The base URL selects WebKit's site-specific keyboard behavior.
    private func load(_ url: String, in view: WKWebView) async throws {
        loaded = false
        view.loadHTMLString("""
            <input autofocus>
            <script>
            window.events = [];
            window.onkeydown = event => {
                event.preventDefault();
                events.push('key');
                setTimeout(() => events.push('fired'), 0);
                const other = setTimeout(() => events.push('cancelled'), 0);
                clearTimeout(other);
            };
            </script>
            """, baseURL: URL(string: url))
        for _ in 0..<200 {
            if loaded { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        fatalError("Local fixture did not load")
    }

    static func main() async throws {
        guard #available(macOS 27, *) else { return }
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let base = WKWebViewConfiguration()
        base.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: window.contentView!.bounds, configuration: base.copy() as! WKWebViewConfiguration)
        let check = DocsTimerCheck()
        view.navigationDelegate = check
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        try await check.load("https://docs.google.com/document/d/local/edit", in: view)
        precondition(base.preferences.isSiteSpecificQuirksModeEnabled, "Changed another tab's preferences")
        window.makeFirstResponder(view)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, characters: "a", charactersIgnoringModifiers: "a",
                                   isARepeat: false, keyCode: 0)!
        view.keyDown(with: key)
        try await Task.sleep(for: .milliseconds(500))
        let result = try await view.evaluateJavaScript("events.join(',')") as? String
        precondition(result == "key,fired", "Unexpected keyboard timers: \(result ?? "nil")")

        for url in [
            "https://docs.google.com/document/u/0/",
            "https://docs.google.com/spreadsheets/d/local/edit",
            "https://example.org/document/d/local/edit"
        ] {
            try await check.load(url, in: view)
            precondition(view.configuration.preferences.isSiteSpecificQuirksModeEnabled, "Quirks disabled for \(url)")
        }
        print("DocsTimerCheck passed")
    }
}
