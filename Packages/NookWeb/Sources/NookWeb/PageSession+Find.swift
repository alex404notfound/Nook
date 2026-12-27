// Licensed under GPL-3.0. See LICENSE.
import WebKit

extension PageSession {
    public typealias FindResult = Result<(matchCount: Int, currentIndex: Int), Error>
    public typealias FindCompletion = @MainActor @Sendable (FindResult) -> Void

    public func findInPage(_ text: String, completion: @escaping FindCompletion) {
        runFind(text: text, step: 0, completion: completion)
    }

    public func findNextInPage(completion: @escaping FindCompletion) {
        runFind(step: 1, completion: completion)
    }

    public func findPreviousInPage(completion: @escaping FindCompletion) {
        runFind(step: -1, completion: completion)
    }

    public func clearFindInPage() {
        runFind(text: "", step: 0) { _ in }
    }

    private func runFind(text: String? = nil, step: Int, completion: @escaping FindCompletion) {
        let windowID = controller?.windowRegistry.activeWindowId
        let visible = windowID.flatMap { controller?.webViews?.webView(for: itemID, in: $0) }
        guard let view = visible ?? primaryWebView else {
            completion(.failure(NSError(domain: "PageSession", code: -1,
                                        userInfo: [NSLocalizedDescriptionKey: "WebView not available"])))
            return
        }
        view.callAsyncJavaScript(Self.findScript, arguments: ["searchText": text ?? "", "step": step],
                                 in: nil, in: Self.findWorld) { result in
            completion(result.map { value in
                guard let pair = value as? [Int], pair.count == 2 else { return (0, 0) }
                return (pair[0], pair[1])
            })
        }
    }

    // Keep the query, match order and index out of the page's JavaScript globals.
    private static let findWorld = WKContentWorld.world(name: "NookFind")
    private static let findScript = #"""
        let state = globalThis.findState;
        if (step === 0) {
            state?.clear();
            if (!searchText || !document.body) return [0, 0];

            // Static ranges paint text without splitting nodes, disturbing selection,
            // or firing the page's DOM mutation observers on every keystroke.
            const matches = [];
            const all = new Highlight();
            const pattern = new RegExp(searchText.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi');
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            for (let node; (node = walker.nextNode());) {
                const tag = node.parentElement?.tagName;
                if (tag === 'SCRIPT' || tag === 'STYLE') continue;
                const text = node.data;
                for (let match; (match = pattern.exec(text));) {
                    const range = new StaticRange({
                        startContainer: node, startOffset: match.index,
                        endContainer: node, endOffset: pattern.lastIndex
                    });
                    matches.push(range);
                    all.add(range);
                }
            }
            if (!matches.length) return [0, 0];

            // A freshly loaded view can lack a layout tree. WebKit will then register
            // the ranges but skip painting them until the next search.
            void document.body.offsetHeight;
            const sheet = new CSSStyleSheet();
            sheet.replaceSync('::highlight(nook-find) {background-color:yellow;color:black}' +
                              '::highlight(nook-current) {background-color:orange;color:black}');
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
            CSS.highlights.set('nook-find', all);
            const current = new Highlight();
            current.priority = 1;
            CSS.highlights.set('nook-current', current);
            function clear() {
                CSS.highlights.delete('nook-find');
                CSS.highlights.delete('nook-current');
                document.adoptedStyleSheets = document.adoptedStyleSheets.filter(s => s !== sheet);
                removeEventListener('pagehide', clear);
                delete globalThis.findState;
            }
            addEventListener('pagehide', clear);
            state = globalThis.findState = { matches, index: 0, current, clear };
        }
        if (!state) return [0, 0];

        const count = state.matches.length;
        state.index = (state.index + step + count) % count;
        const match = state.matches[state.index];
        const node = match.startContainer;
        if (!node.isConnected || match.endOffset > node.length) {
            state.clear();
            return [0, 0];
        }
        state.current.clear();
        state.current.add(match);

        // Bring nested scrollers into view, then center the exact line, even in a
        // single long text node. Only the active match needs layout information.
        const line = document.createRange();
        line.setStart(node, match.startOffset);
        line.setEnd(node, match.endOffset);
        for (let p = node.parentElement; p && p !== document.scrollingElement; p = p.parentElement) {
            if (p.scrollHeight <= p.clientHeight && p.scrollWidth <= p.clientWidth) continue;
            const rect = line.getBoundingClientRect();
            const box = p.getBoundingClientRect();
            p.scrollBy({top: rect.y - box.y + (rect.height - p.clientHeight) / 2,
                        left: rect.x - box.x + (rect.width - p.clientWidth) / 2, behavior:'instant'});
        }
        const rect = line.getBoundingClientRect();
        window.scrollBy({top: rect.y + (rect.height - innerHeight) / 2,
                         left: rect.x + (rect.width - innerWidth) / 2, behavior:'instant'});
        return [count, state.index + 1];
        """#
}
