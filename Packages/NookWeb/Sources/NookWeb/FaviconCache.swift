// Licensed under GPL-3.0. See LICENSE.
//
//  FaviconCache.swift
//  Nook
//
//  Global favicon cache, shared across profiles by design to raise the hit rate and avoid
//  duplicate downloads. Memory LRU of 200 entries plus a disk cache at
//  ~/Library/Caches/FaviconCache/{key}.png that survives relaunch. Disk I/O runs on a
//  background queue.
//

import Foundation
import SwiftUI
#if os(macOS)
import ImageIO
#endif

public final class FaviconCache: @unchecked Sendable {
    public static let shared = FaviconCache()

    public static let maxMemoryEntries = 200

    private struct Entry {
        let nsImage: PlatformImage
        let image: SwiftUI.Image
    }

    private var memory: [String: Entry] = [:]
    /// Insertion order for LRU eviction.
    private var order: [String] = []
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "favicon.cache", attributes: .concurrent)

    #if os(macOS)
    private struct Request: Hashable {
        let host: String
        let privateProfile: UUID?
    }

    private final class Download: @unchecked Sendable {
        let task: Task<PlatformImage?, Never>
        var waiters = 0 // protected by the cache lock

        init(_ fetch: @escaping @Sendable () async -> PlatformImage?) {
            task = Task.detached(priority: .utility, operation: fetch)
        }
    }
    private var downloads: [Request: Download] = [:]
    #endif

    public let directory: URL

    init(directory: URL? = nil) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.directory = directory ?? caches.appendingPathComponent("FaviconCache")
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    /// Cache key for a page: the host, plus `_port` when the port is not the scheme's default.
    public static func key(for url: URL) -> String? {
        guard let host = url.host else { return nil }
        guard let port = url.port, port != (url.scheme == "https" ? 443 : 80) else { return host }
        return "\(host)_\(port)"
    }

    // MARK: - Lookup

    /// Memory cache only, synchronous.
    public func image(for key: String) -> PlatformImage? {
        lock.withLock { memory[key]?.nsImage }
    }

    /// Memory cache only, as a SwiftUI image.
    public func swiftUIImage(for key: String) -> SwiftUI.Image? {
        lock.withLock { memory[key]?.image }
    }

    /// Memory first, then disk off the main thread. A disk hit is promoted to memory.
    public func cachedImage(for key: String) async -> PlatformImage? {
        if let hit = image(for: key) { return hit }
        return await withCheckedContinuation { continuation in
            queue.async {
                let image = self.readFromDisk(key)
                if let image { self.insert(Entry(nsImage: image, image: SwiftUI.Image(platformImage: image)), for: key) }
                continuation.resume(returning: image)
            }
        }
    }

    /// Synchronous disk read with promotion to memory. For startup restore of a few visible rows.
    public func imageFromDiskSync(for key: String) -> PlatformImage? {
        guard let image = readFromDisk(key) else { return nil }
        insert(Entry(nsImage: image, image: SwiftUI.Image(platformImage: image)), for: key)
        return image
    }

    /// How long a stored favicon is trusted before a visit fetches it again.
    public static let maxAge: TimeInterval = 24 * 60 * 60

    /// True when the disk copy is older than `maxAge`. Memory-only entries (private pages) are never stale.
    public func isStale(_ key: String) async -> Bool {
        let url = fileURL(key)
        return await withCheckedContinuation { continuation in
            queue.async {
                let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                continuation.resume(returning: modified.map { -$0.timeIntervalSinceNow > Self.maxAge } ?? false)
            }
        }
    }

    // MARK: - Store

    #if os(macOS)
    /// All callers for one site share the work, even when several history rows appear together.
    /// Private results are returned to their pages and never enter either shared cache.
    func request(for key: String, privateProfile: UUID? = nil, replacing stale: PlatformImage? = nil,
                 fetch: @escaping @Sendable () async -> PlatformImage?) async -> PlatformImage? {
        guard !Task.isCancelled else { return nil }
        let id = Request(host: key, privateProfile: privateProfile)
        let download = lock.withLock {
            let download = downloads[id] ?? Download { [weak self] in
                // A different caller may have filled the cache since the initial disk lookup.
                if privateProfile == nil, let latest = self?.image(for: key), latest !== stale { return latest }
                guard !Task.isCancelled, let result = await fetch(), !Task.isCancelled else { return nil }
                if privateProfile == nil { self?.store(result, for: key) }
                return result
            }
            downloads[id] = download
            download.waiters += 1
            return download
        }
        return await withTaskCancellationHandler {
            let result = await download.task.value
            lock.withLock {
                if downloads[id] === download { downloads[id] = nil }
            }
            return Task.isCancelled ? nil : result
        } onCancel: {
            let cancel = self.lock.withLock {
                download.waiters -= 1
                guard download.waiters == 0, self.downloads[id] === download else { return false }
                self.downloads[id] = nil
                return true
            }
            if cancel { download.task.cancel() }
        }
    }

    /// Enough pixels for a 32 pt Retina tile. Avoid decoding launch icons at their original size.
    static let iconPixels = 64

    static func thumbnail(_ data: Data) -> PlatformImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: iconPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            // AppKit also accepts vector formats that ImageIO does not thumbnail.
            return PlatformImage(data: data)
        }
        return PlatformImage(cgImage: image, size: .zero)
    }
    #endif

    /// Stores in memory and writes a PNG to disk.
    public func store(_ image: PlatformImage, for key: String) {
        store(image, for: key, toDisk: true)
    }

    func store(_ image: PlatformImage, for key: String, toDisk: Bool) {
        insert(Entry(nsImage: image, image: SwiftUI.Image(platformImage: image)), for: key)
        guard toDisk else { return }
        let url = fileURL(key)
        #if os(macOS)
        // Keep encoding off the main actor and ordered with cache reads and clears.
        queue.async(flags: .barrier) {
            guard let png = image.pngData() else { return }
            try? png.write(to: url)
        }
        #else
        guard let png = image.pngData() else { return }
        queue.async(flags: .barrier) {
            try? png.write(to: url)
        }
        #endif
    }

    // MARK: - Maintenance

    public func clear() {
        #if os(macOS)
        let pending = lock.withLock {
            let pending = Array(downloads.values)
            downloads.removeAll()
            return pending
        }
        for download in pending { download.task.cancel() }
        #endif
        lock.withLock {
            memory.removeAll()
            order.removeAll()
        }
        let dir = directory
        queue.async(flags: .barrier) {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Entry counts in memory and on disk.
    public func stats() -> (memory: Int, disk: Int) {
        let memoryCount = lock.withLock { memory.count }
        let diskCount = (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
        return (memoryCount, diskCount)
    }

    /// Keys currently in memory.
    public var memoryKeys: [String] {
        lock.withLock { Array(memory.keys) }
    }

    // MARK: - Private

    private func insert(_ entry: Entry, for key: String) {
        var evicted: [String] = []
        lock.withLock {
            memory[key] = entry
            order.removeAll { $0 == key }
            order.append(key)
            if memory.count > Self.maxMemoryEntries {
                let count = memory.count - Self.maxMemoryEntries + 20
                evicted = Array(order.prefix(count))
                for old in evicted { memory.removeValue(forKey: old) }
                order.removeFirst(min(count, order.count))
            }
        }
        guard !evicted.isEmpty else { return }
        let urls = evicted.map(fileURL)
        queue.async(flags: .barrier) {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func fileURL(_ key: String) -> URL {
        directory.appendingPathComponent(fileName(key))
    }

    /// Only [A-Za-z0-9._-] survive; the rest (IPv6 colons, slashes) become `_`.
    func fileName(_ key: String) -> String {
        let safe = key.unicodeScalars.map { c -> Character in
            let ok = c.isASCII && (c.properties.isAlphabetic || ("0"..."9").contains(c) || "._-".unicodeScalars.contains(c))
            return ok ? Character(c) : "_"
        }
        return String(safe) + ".png"
    }

    private func readFromDisk(_ key: String) -> PlatformImage? {
        guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
        #if os(macOS)
        return Self.thumbnail(data)
        #else
        return PlatformImage(data: data)
        #endif
    }
}
