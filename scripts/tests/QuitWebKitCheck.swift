// Licensed under GPL-3.0. See LICENSE.

import Foundation
import WebKit

@main
@MainActor
enum QuitWebKitCheck {
    private struct Failure: Error {}

    static func main() async throws {
        for _ in 0..<2 {
            let id = UUID()
            let archive = FileManager.default.temporaryDirectory
                .appendingPathComponent("session-\(id.uuidString).archive")
            defer { try? FileManager.default.removeItem(at: archive) }
            do {
                try await check(id: id, archive: archive)
                try await WKWebsiteDataStore.remove(forIdentifier: id)
            } catch {
                try? await WKWebsiteDataStore.remove(forIdentifier: id)
                throw error
            }
        }
        print("QuitWebKitCheck passed: session cookies archived, persistent cookies preserved.")
    }

    private static func check(id: UUID, archive: URL) async throws {
        let store = WKWebsiteDataStore(forIdentifier: id)
        for domain in ["example.com", "otherexample.com"] {
            for name in ["session", "persistent"] {
                var properties: [HTTPCookiePropertyKey: Any] = [
                    .domain: domain, .name: name, .value: "v-\(domain)-\(name)", .path: "/"
                ]
                if name == "persistent" { properties[.expires] = Date(timeIntervalSinceNow: 3600) }
                guard let cookie = HTTPCookie(properties: properties) else { throw Failure() }
                await store.httpCookieStore.setCookie(cookie)
            }
        }
        let before = await store.httpCookieStore.allCookies()
        let seeded = Set(before.map { "\($0.domain)/\($0.name)" })
        guard seeded == Set(["example.com/session", "example.com/persistent",
                             "otherexample.com/session", "otherexample.com/persistent"])
            && before.count == 4 else { throw Failure() }

        try await QuitWebsiteData.clearSites(in: store, archive: archive, live: true,
                                             exceptions: ["example.com"])

        let after = await store.httpCookieStore.allCookies()
        guard Set(after.map { "\($0.domain)/\($0.name)" })
                == Set(["example.com/session", "example.com/persistent"]) else { throw Failure() }
        for cookie in after where cookie.name == "session" {
            guard cookie.isSessionOnly else { throw Failure() }
        }
        for cookie in after where cookie.name == "persistent" {
            guard !cookie.isSessionOnly, let expires = cookie.expiresDate, expires > Date() else { throw Failure() }
        }
        let restored = try SessionCookieArchive.read(archive)
        guard Set(restored.map { "\($0.domain)/\($0.name)" })
                == Set(["example.com/session"]) else { throw Failure() }
    }
}
