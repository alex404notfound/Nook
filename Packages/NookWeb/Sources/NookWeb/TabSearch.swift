// Licensed under GPL-3.0. See LICENSE.
import Foundation

/// The palette needs only a few rows. Rank each tab once, keeping the best rows in order.
struct TabSearch {
    struct Match {
        let id: UUID
        let title: String
        let url: URL
        fileprivate let spaceOrder: Int
        fileprivate let titleMatch: Bool
        fileprivate let titleLength: Int
    }

    private let words: [String]
    private let limit: Int
    private let recent: [UUID: Int]
    private let lastActive: [UUID: Date]
    private(set) var matches: [Match] = []

    init(words: [String], limit: Int, recent: [UUID] = [], lastActive: [UUID: Date] = [:]) {
        self.words = words
        self.limit = limit
        self.recent = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        self.lastActive = lastActive
    }

    /// Space zero is the current space. A tie within a space keeps the tree's iteration order.
    mutating func consider(id: UUID, title: String, url: URL, spaceOrder: Int) {
        guard limit > 0 else { return }
        let titleMatch: Bool
        if words.isEmpty {
            titleMatch = false
        } else {
            let lowerTitle = title.lowercased()
            titleMatch = words.allSatisfy(lowerTitle.contains)
            if !titleMatch {
                let text = lowerTitle + " " + url.absoluteString.lowercased()
                guard words.allSatisfy(text.contains) else { return }
            }
        }
        let row = Match(id: id, title: title, url: url, spaceOrder: spaceOrder,
                        titleMatch: titleMatch, titleLength: words.isEmpty ? 0 : title.count)
        if matches.count == limit, let last = matches.last, !precedes(row, last) { return }
        let position = matches.firstIndex { precedes(row, $0) } ?? matches.count
        matches.insert(row, at: position)
        if matches.count > limit { matches.removeLast() }
    }

    private func precedes(_ lhs: Match, _ rhs: Match) -> Bool {
        if words.isEmpty {
            // The window's recent list also covers private tabs, which have no device stamps.
            let l = recent[lhs.id] ?? .max, r = recent[rhs.id] ?? .max
            if l != r { return l < r }
            let ld = lastActive[lhs.id] ?? .distantPast, rd = lastActive[rhs.id] ?? .distantPast
            if ld != rd { return ld > rd }
        } else {
            if lhs.titleMatch != rhs.titleMatch { return lhs.titleMatch }
            if (lhs.spaceOrder == 0) != (rhs.spaceOrder == 0) { return lhs.spaceOrder == 0 }
            if lhs.titleLength != rhs.titleLength { return lhs.titleLength < rhs.titleLength }
        }
        return lhs.spaceOrder < rhs.spaceOrder
    }
}
