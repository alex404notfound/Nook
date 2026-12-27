// Licensed under GPL-3.0. See LICENSE.
import WebKit

@MainActor
enum StartupNavigation {
    /// Stop warming after a slow page. Cancelling the wait leaves the navigation alone.
    static func wait(for view: WKWebView, timeout: Duration = .seconds(10)) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard view.isLoading else { return true }

        // A fast local page can finish between reads of a publisher's async values.
        // Buffer the first completion even if WebKit reports it before the first await.
        let (completions, signal) = AsyncStream<Void>.makeStream()
        let observation = view.observe(\.isLoading, options: [.initial, .new]) { _, change in
            if change.newValue == false {
                signal.yield()
                signal.finish()
            }
        }
        let deadline = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            signal.finish()
        }
        defer {
            observation.invalidate()
            deadline.cancel()
            signal.finish()
        }
        var iterator = completions.makeAsyncIterator()
        return await iterator.next() != nil && !Task.isCancelled
    }
}
