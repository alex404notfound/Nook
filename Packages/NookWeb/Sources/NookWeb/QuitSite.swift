// Licensed under GPL-3.0. See LICENSE.

import Foundation
import Network

/// Site boundaries for the exception editor and the persisted cookie mirror.
/// Keep the bundled Mozilla public suffix list (including private domains) in sync
/// with https://publicsuffix.org/list/public_suffix_list.dat when updating WebKit.
public enum QuitSite {
    private static let rules: Set<String> = {
        #if SWIFT_PACKAGE
        let url = Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat", subdirectory: "Resources")
        #else
        // Standalone regression executable.
        let url: URL? = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Resources/public_suffix_list.dat")
        #endif
        guard let url, let source = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        guard source.contains("// ===END PRIVATE DOMAINS===") else { return [] }
        // Newer private suffixes absent from the system-provided list.
        var result: Set<String> = ["pages.dev", "vercel.app", "netlify.app", "web.app", "firebaseapp.com", "onrender.com"]
        for line in source.split(whereSeparator: \.isNewline) where !line.hasPrefix("//") {
            let rule = String(line)
            if rule.utf8.allSatisfy({ $0 < 128 }) {
                result.insert(rule)
            } else {
                let prefix = rule.hasPrefix("!") ? "!" : (rule.hasPrefix("*.") ? "*." : "")
                if let host = URL(string: "https://" + rule.dropFirst(prefix.count))?.host {
                    result.insert(prefix + host)
                }
            }
        }
        return result
    }()

    public static func isExact(_ host: String) -> Bool {
        host == "localhost" || IPv4Address(host) != nil || IPv6Address(host) != nil
    }

    /// Accept HTTP(S) URLs, bare host[:port] values, and WebKit cookie domains.
    private static func host(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix(".") { value.removeFirst() }
        if let address = IPv6Address(value), !value.contains("%") { return address.debugDescription }
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            guard !value.contains("://") else { return nil }
            value = "https://" + value
        }
        guard !value.contains("\\"), let url = URL(string: value),
              ["https", "http"].contains(url.scheme), url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 443), var host = url.host else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]"), !host.contains("%") {
            return IPv6Address(String(host.dropFirst().dropLast()))?.debugDescription
        }
        return host
    }

    public static func domain(_ input: String) -> String? {
        guard let host = host(input) else { return nil }
        if isExact(host) { return host }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !rules.isEmpty, host.utf8.count <= 253, parts.count >= 2,
              parts.last?.allSatisfy(\.isNumber) == false,
              parts.allSatisfy({ part in
                  (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                  part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }

        // Longest matching suffix wins. A !rule makes its first label registrable.
        var suffixLength = 1
        for length in 1...parts.count {
            let suffix = parts.suffix(length).joined(separator: ".")
            if rules.contains("!" + suffix) { return suffix }
            if rules.contains(suffix) { suffixLength = length }
            if length < parts.count && rules.contains("*." + suffix) { suffixLength = length + 1 }
        }
        guard parts.count > suffixLength else { return nil }
        return parts.suffix(suffixLength + 1).joined(separator: ".")
    }

    /// The same domain boundary used by CacheManager.siteDataDomain. WebKit
    /// sometimes groups more broadly than the local list (for example, a new
    /// private suffix). Deleting that group would also delete the kept site.
    public static func broaderGroup(for site: String, in groups: Set<String>) -> String? {
        guard !isExact(site) else { return nil }
        var suffix = site[...]
        while let dot = suffix.firstIndex(of: ".") {
            suffix = suffix[suffix.index(after: dot)...]
            if groups.contains(String(suffix)) { return String(suffix) }
        }
        return nil
    }

    /// If the resource is missing or a rule change makes an exception broader
    /// or narrower, leave the category pending instead of deleting the site.
    static func validExceptions(_ exceptions: Set<String>) -> Bool {
        exceptions.allSatisfy { domain($0) == $0 }
    }

    public static func keeps(_ host: String, exceptions: Set<String>) -> Bool {
        guard !exceptions.isEmpty, let site = domain(host) else { return false }
        return exceptions.contains(site)
    }
}
