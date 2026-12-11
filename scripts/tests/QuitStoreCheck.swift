// Licensed under GPL-3.0. See LICENSE.
//
// Standalone test double for WebKit's store. Compile separately from the app.
// The real cleanup code uses these stores without starting a network process.
import Foundation
import WebKit

@MainActor
public final class WKWebsiteDataStore {
    struct Record { let displayName: String }

    final class Cookies {
        var values: [HTTPCookie] = []
        func allCookies() async -> [HTTPCookie] { values }
        func deleteCookie(_ cookie: HTTPCookie) async {
            values.removeAll { $0.domain == cookie.domain && $0.name == cookie.name }
        }
    }

    let httpCookieStore = Cookies()
    var data: [String: Set<String>] = [:]
    var ignoreRemoval = false

    func dataRecords(ofTypes types: Set<String>) async -> [Record] {
        data.compactMap { host, stored in stored.isDisjoint(with: types) ? nil : Record(displayName: host) }
    }

    func removeData(ofTypes types: Set<String>, modifiedSince: Date) async {
        await removeData(ofTypes: types, for: dataRecords(ofTypes: types))
    }

    func removeData(ofTypes types: Set<String>, for records: [Record]) async {
        guard !ignoreRemoval else { return }
        for record in records {
            data[record.displayName]?.subtract(types)
            if types.contains(WKWebsiteDataTypeCookies) {
                httpCookieStore.values.removeAll { $0.domain == record.displayName }
            }
        }
    }
}

@main
struct QuitStoreCheck {
    @MainActor static func main() async throws {
        let sites: Set<String> = ["example.com", "otherexample.com"]
        let storage: Set<String> = [WKWebsiteDataTypeCookies, WKWebsiteDataTypeLocalStorage,
                                    WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeFetchCache]
        let caches: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        let unselected = "Unrelated data"
        let all = storage.union(caches).union([unselected])

        for kept in [Set<String>(), ["example.com"], sites] {
            for _ in 0..<2 {
                let store = WKWebsiteDataStore()
                for site in sites {
                    store.data[site] = all
                    for domain in [site, ".login." + site] {
                        store.httpCookieStore.values.append(HTTPCookie(properties: [
                            .name: "token", .domain: domain, .path: "/", .value: "test"
                        ])!)
                    }
                }
                try await QuitWebsiteData.clearSites(in: store, archive: nil, live: true, exceptions: kept)
                for site in sites {
                    let expected = kept.contains(site) ? all : all.subtracting(storage)
                    precondition(store.data[site] == expected)
                }
                precondition(store.httpCookieStore.values.count == kept.count * 2)
                await QuitWebsiteData.clearCache(in: store)
                for site in sites {
                    let expected = kept.contains(site) ? storage.union([unselected]) : [unselected]
                    precondition(store.data[site] == expected)
                }
                precondition(store.httpCookieStore.values.count == kept.count * 2)
            }
        }
        let grouped = WKWebsiteDataStore()
        grouped.data["github.io"] = storage
        do {
            try await QuitWebsiteData.clearSites(in: grouped, archive: nil, live: true, exceptions: ["a.github.io"])
            fatalError("A broader record would clear the kept site")
        } catch QuitWebsiteData.CleanupError.invalidExceptions { }
        precondition(grouped.data["github.io"] == storage)
        let failed = WKWebsiteDataStore()
        failed.data["example.com"] = storage
        failed.ignoreRemoval = true
        do {
            try await QuitWebsiteData.clearSites(in: failed, archive: nil, live: true, exceptions: [])
            fatalError("Missed an incomplete removal")
        } catch QuitWebsiteData.CleanupError.remainingData { }
        print("QuitStoreCheck passed (simulated WebKit stores)")
    }
}
