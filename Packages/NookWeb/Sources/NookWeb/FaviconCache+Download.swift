// Licensed under GPL-3.0. See LICENSE.
#if os(macOS)
import FaviconFinder
import Foundation

extension FaviconCache {
    /// A visible history row may fill a cache miss. Only page visits refresh stale icons.
    public func historyIcon(for url: URL) async -> PlatformImage? {
        guard url.scheme == "http" || url.scheme == "https", let host = Self.key(for: url) else { return nil }
        if let cached = await cachedImage(for: host) { return cached }
        return await download(for: url, key: host, replacing: nil)
    }

    func download(for url: URL, key: String, replacing cached: PlatformImage?) async -> PlatformImage? {
        await request(for: key, replacing: cached) {
            let finder = FaviconFinder(url: url)
            let candidates = await withTaskCancellationHandler {
                (try? await finder.fetchFaviconURLs()) ?? []
            } onCancel: {
                finder.cancel()
            }
            // Fetch only the most suitable icon. Failed candidates fall through to the next.
            var tried = Set<URL>()
            for candidate in candidates.sorted(by: { Self.priority($0) < Self.priority($1) }) {
                guard !Task.isCancelled else { return nil }
                guard tried.insert(candidate.source).inserted else { continue }
                if let data = try? await candidate.download().image?.data,
                   let icon = Self.thumbnail(data) { return icon }
            }
            guard let root = URL(string: "/favicon.ico", relativeTo: url)?.absoluteURL,
                  !tried.contains(root) else { return nil }
            return await Self.downloadRoot(root, using: .shared)
        }
    }

    private static func priority(_ candidate: FaviconURL) -> (Int, Double) {
        // Social previews may be full-sized photographs. Try real icons first.
        switch candidate.format {
        case .metaThumbnail, .metaOpenGraphImage: return (3, 0)
        default: break
        }
        guard let size = candidate.size else { return (2, 0) }
        let side = min(size.width, size.height)
        return side >= Double(iconPixels) ? (0, side) : (1, -side)
    }

    static func downloadRoot(_ root: URL, using session: URLSession) async -> PlatformImage? {
        guard !Task.isCancelled, let (data, response) = try? await session.data(from: root),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return nil }
        return thumbnail(data)
    }
}
#endif
