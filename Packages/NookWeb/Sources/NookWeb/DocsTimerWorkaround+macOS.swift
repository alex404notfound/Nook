// Licensed under GPL-3.0. See LICENSE.

#if os(macOS)
import WebKit

extension WKWebView {
    /// WebKit 22626 can defer a Docs keydown timeout indefinitely. Clearing a
    /// second timer stops DOMTimerHoldingTank's release timer, so DOMTimer::fired
    /// keeps rescheduling the first at zero delay. See DocsTimerCheck.swift.
    /// Apply at commit so failed navigations leave the current editor alone.
    func updateDocsTimerWorkaround() {
        guard #available(macOS 27, *) else { return }
        let path = url?.path ?? ""
        let isEditor = url?.scheme == "https" && url?.host?.lowercased() == "docs.google.com"
            && path.hasPrefix("/document/") && path.contains("/d/")
        // WebKit exposes one switch for all site quirks. Restore Nook's default
        // when this view leaves the editor, including on Back and Forward.
        let enableQuirks = !isEditor
        let preferences = configuration.preferences
        if preferences.isSiteSpecificQuirksModeEnabled != enableQuirks {
            preferences.isSiteSpecificQuirksModeEnabled = enableQuirks
        }
    }
}
#endif
