// Licensed under GPL-3.0. See LICENSE.
import Foundation
import WebKit

@main
struct QuitCookiesCheck {
    static func cookie(_ domain: String, value: String, persistent: Bool = false) -> HTTPCookie {
        var fields: [HTTPCookiePropertyKey: Any] = [.domain: domain, .name: "token", .value: value, .path: "/"]
        if persistent { fields[.expires] = Date().addingTimeInterval(3600) }
        return HTTPCookie(properties: fields)!
    }

    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let seed = [cookie(".example.com", value: "saved"), cookie(".otherexample.com", value: "drop")]
        for live in [true, false] {
            let url = root.appendingPathComponent(UUID().uuidString + ".plist")
            try SessionCookieArchive.write(SessionCookieArchive.encode(seed), to: url)
            let now = [cookie("login.example.com", value: "latest"), seed[1],
                       cookie("example.com", value: "persistent", persistent: true)]
            try SessionCookieArchive.retain(at: url, live: live ? now : nil, exceptions: ["example.com"])
            let reopened = try SessionCookieArchive.read(url)
            precondition(reopened.map(\.value) == [live ? "latest" : "saved"])
            try SessionCookieArchive.retain(at: url, live: seed, exceptions: ["example.com", "otherexample.com"])
            let all = try SessionCookieArchive.read(url)
            precondition(all.count == 2)
            try SessionCookieArchive.retain(at: url, live: nil, exceptions: [])
            precondition(!FileManager.default.fileExists(atPath: url.path))
            let absent = try SessionCookieArchive.read(url)
            precondition(absent.isEmpty)
        }
        precondition(QuitWebsiteData.cacheTypes.isDisjoint(with: QuitWebsiteData.siteTypes))
        precondition(QuitWebsiteData.siteTypes.contains(WKWebsiteDataTypeFetchCache))
        precondition(QuitWebsiteData.siteTypes.contains(WKWebsiteDataTypeCookies))
        print("QuitCookiesCheck passed")
    }
}
