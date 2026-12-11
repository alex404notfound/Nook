// Licensed under GPL-3.0. See LICENSE.
import Foundation

@main
struct QuitSiteCheck {
    static func main() {
        let valid = [
            "HTTPS://Login.Example.CO.UK:443/a?b=1": "example.co.uk",
            ".login.Example.COM.": "example.com",
            "bücher.de": "xn--bcher-kva.de",
            "localhost:8080": "localhost",
            "127.0.0.1:443": "127.0.0.1",
            "https://[::1]:443/": "::1",
            "test.www.ck": "www.ck",
            "x.a.b.ck": "a.b.ck",
            "a.demo.github.io": "demo.github.io",
            "x.test.pages.dev": "test.pages.dev"
        ]
        for (input, expected) in valid {
            precondition(QuitSite.domain(input) == expected, input)
        }
        for invalid in ["", ".", "co.uk", "com", "b.ck", "github.io", "*.com", "a..example.com",
                        "file:///abc", "https://x:y@evil.com", "bad host.org", "a.test:99999", "-a.com"] {
            precondition(QuitSite.domain(invalid) == nil, invalid)
        }
        let kept: Set<String> = ["example.com", "a.github.io", "localhost", "127.0.0.1"]
        precondition(QuitSite.broaderGroup(for: "a.github.io", in: ["github.io"]) == "github.io")
        precondition(QuitSite.broaderGroup(for: "a.github.io", in: ["b.github.io"]) == nil)
        precondition(QuitSite.validExceptions(kept))
        precondition(!QuitSite.validExceptions(["github.io", "example.com"]))
        precondition(!QuitSite.validExceptions(["login.example.com"]))
        for other in ["otherexample.com", "example.com.evil.org", "b.github.io", "x.localhost", "127.0.0.2"] {
            precondition(!QuitSite.keeps(other, exceptions: kept), other)
        }
        precondition(QuitSite.keeps(".accounts.EXAMPLE.COM", exceptions: kept))
        print("QuitSiteCheck passed")
    }
}
