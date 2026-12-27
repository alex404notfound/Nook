// Licensed under GPL-3.0. See LICENSE.
// swiftc Packages/NookWeb/Sources/NookWeb/FaviconCache.swift \
//        Packages/NookWeb/Checks/FaviconKeyShim.swift \
//        Packages/NookWeb/Checks/FaviconCacheCheck.swift -o /tmp/favicon-cache-check && /tmp/favicon-cache-check

import AppKit

@main
struct FaviconCacheCheck {
    private actor Downloads {
        var count = 0
        func fetch(_ data: Data) async -> NSImage? {
            count += 1
            try? await Task.sleep(for: .milliseconds(30))
            return FaviconCache.thumbnail(data)
        }
    }

    static func main() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FaviconCache(directory: dir)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 256,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let data = bitmap.representation(using: .png, properties: [:])!
        let icon = FaviconCache.thumbnail(data)!
        let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        precondition(cg.width == FaviconCache.iconPixels && cg.height == cg.width / 2)

        let host = "example.org"
        let downloads = Downloads()
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 {
                group.addTask { await cache.request(for: host) { await downloads.fetch(data) } != nil }
            }
            for await success in group { precondition(success) }
        }
        let count = await downloads.count
        precondition(count == 1)
        let old = cache.image(for: host)!
        let refreshed = await cache.request(for: host, replacing: old) { FaviconCache.thumbnail(data) }
        precondition(refreshed != nil && refreshed !== old && cache.image(for: host) === refreshed)

        // Concurrent private windows neither reuse the normal icon nor populate either cache.
        async let first = cache.request(for: host, privateProfile: UUID()) { await downloads.fetch(data) }
        async let second = cache.request(for: host, privateProfile: UUID()) { await downloads.fetch(data) }
        let (a, b) = await (first, second)
        precondition(a != nil && b != nil && a !== b && a !== refreshed && b !== refreshed)
        precondition(cache.image(for: host) === refreshed)
        let privateHost = "private.example.org"
        _ = await cache.request(for: privateHost, privateProfile: UUID()) { FaviconCache.thumbnail(data) }
        let privateIcon = await cache.cachedImage(for: privateHost)
        precondition(privateIcon == nil && cache.stats().disk == 1)

        // The last caller leaving cancels the underlying request even when its work ignores cancellation.
        let (started, announce) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        let task = Task {
            await cache.request(for: "cancel.example.org") {
                announce.finish()
                for await _ in release {}
                return FaviconCache.thumbnail(data)
            }
        }
        for await _ in started {}
        task.cancel()
        finish.finish()
        let value = await task.value
        precondition(value == nil && cache.image(for: "cancel.example.org") == nil)
        print("FaviconCacheCheck passed")
    }
}
