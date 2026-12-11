// Licensed under GPL-3.0. See LICENSE.

import Foundation
import WebKit

/// The app also persists session-only cookies outside WebKit. Work directly on the
/// archive during recovery, before any Profile can restore it into a live store.
enum SessionCookieArchive {
    static func read(_ url: URL) throws -> [HTTPCookie] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        guard let rows = try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { throw CocoaError(.fileReadCorruptFile) }
        return rows.compactMap { row in
            HTTPCookie(properties: Dictionary(uniqueKeysWithValues: row.map { (HTTPCookiePropertyKey($0.key), $0.value) }))
        }
    }

    static func encode(_ cookies: [HTTPCookie]) throws -> Data {
        let rows = cookies.compactMap { cookie in
            cookie.properties.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) }
        }
        return try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0)
    }

    static func write(_ data: Data?, to url: URL) throws {
        guard let data else {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func retain(at url: URL, live: [HTTPCookie]?, exceptions: Set<String>) throws {
        guard !exceptions.isEmpty else { return try write(nil, to: url) }
        let cookies = try live ?? read(url)
        let kept = cookies.filter { $0.isSessionOnly && QuitSite.keeps($0.domain, exceptions: exceptions) }
        try write(kept.isEmpty ? nil : encode(kept), to: url)
    }
}

@MainActor
public enum QuitWebsiteData {
    // Use explicit types so new WebKit categories never silently become opt-in.
    static let cacheTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
    static let siteTypes: Set<String> = [
        WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage,
        WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases, WKWebsiteDataTypeFileSystem,
        WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeServiceWorkerRegistrations,
        WKWebsiteDataTypeMediaKeys, WKWebsiteDataTypeHashSalt
    ]

    public static func sites(in store: WKWebsiteDataStore) async -> Set<String> {
        let records = await store.dataRecords(ofTypes: siteTypes)
        return Set(records.map { $0.displayName.lowercased() })
    }

    public static func savedCookieSites(at archive: URL) -> Set<String> {
        let cookies = (try? SessionCookieArchive.read(archive)) ?? []
        return Set(cookies.compactMap { QuitSite.domain($0.domain) })
    }

    public static func clearCache(in store: WKWebsiteDataStore) async {
        await store.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast)
    }

    enum CleanupError: Error { case remainingData, invalidExceptions }

    public static func clearSites(in store: WKWebsiteDataStore, archive: URL?,
                                  live: Bool, exceptions: Set<String>) async throws {
        guard QuitSite.validExceptions(exceptions) else { throw CleanupError.invalidExceptions }
        let records = exceptions.isEmpty ? [] : await store.dataRecords(ofTypes: siteTypes)
        let groups = Set(records.map { $0.displayName.lowercased() })
        guard !exceptions.contains(where: { QuitSite.broaderGroup(for: $0, in: groups) != nil }) else {
            throw CleanupError.invalidExceptions
        }
        try Task.checkCancellation()
        if let archive {
            let cookies = live && !exceptions.isEmpty ? await store.httpCookieStore.allCookies() : nil
            try Task.checkCancellation()
            try SessionCookieArchive.retain(at: archive, live: cookies, exceptions: exceptions)
        }
        if exceptions.isEmpty {
            await store.removeData(ofTypes: siteTypes, modifiedSince: .distantPast)
        } else {
            let remove = records.filter { !QuitSite.keeps($0.displayName, exceptions: exceptions) }
            try Task.checkCancellation()
            if !remove.isEmpty { await store.removeData(ofTypes: siteTypes, for: remove) }
        }
        // Some session cookies have no corresponding website record.
        let cookies = store.httpCookieStore
        for cookie in await cookies.allCookies() where !QuitSite.keeps(cookie.domain, exceptions: exceptions) {
            try Task.checkCancellation()
            await cookies.deleteCookie(cookie)
        }
        try Task.checkCancellation()
        let remaining = await cookies.allCookies()
        guard remaining.allSatisfy({ QuitSite.keeps($0.domain, exceptions: exceptions) }) else {
            throw CleanupError.remainingData
        }
        // WebKit returns no error from removeData. Check durable page storage too.
        let storage = await store.dataRecords(ofTypes: [
            WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeFileSystem, WKWebsiteDataTypeFetchCache
        ])
        guard storage.allSatisfy({ QuitSite.keeps($0.displayName, exceptions: exceptions) }) else {
            throw CleanupError.remainingData
        }
    }
}
