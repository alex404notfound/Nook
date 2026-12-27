// Licensed under GPL-3.0. See LICENSE.
// swiftc Packages/NookWeb/Sources/NookWeb/TabSearch.swift \
//        Packages/NookWeb/Checks/TabSearchCheck.swift -o /tmp/tab-search-check && /tmp/tab-search-check

import Foundation

@main
struct TabSearchCheck {
    static func main() {
        let ids = (0..<8).map { _ in UUID() }
        let tabs = [
            ("Work", "notes", 0), ("Work notes", "a", 2), ("WORK notes", "b", 1),
            ("Notes for work", "c", 0), ("Work Notes", "d", 0), ("Work Notes", "e", 0),
            ("Other", "work", 0), ("Other", "work-notes", 1)
        ]
        func search(_ words: [String], limit: Int) -> [Int] {
            var results = TabSearch(words: words, limit: limit, recent: [ids[1], ids[2], ids[1]],
                                    lastActive: [ids[0]: .distantFuture, ids[3]: Date()])
            for (index, (title, path, order)) in tabs.enumerated() {
                results.consider(id: ids[index], title: title, url: URL(string: "https://example.org/\(path)")!,
                                 spaceOrder: order)
            }
            return results.matches.map { ids.firstIndex(of: $0.id)! }
        }
        // Title matches first, current space before others, shorter titles first.
        // Ties retain space order and then the order encountered within a space.
        precondition(search(["notes", "work"], limit: 3) == [4, 5, 3])
        precondition(search(["work", "notes"], limit: 8) == [4, 5, 3, 2, 1, 0, 7])
        precondition(search(["work", "notes"], limit: 0).isEmpty)
        precondition(search(["missing"], limit: 5).isEmpty)
        // Empty input ignores titles and URLs. Window recency wins over device timestamps.
        precondition(search([], limit: 8) == [1, 2, 0, 3, 4, 5, 6, 7])
        precondition(search([], limit: 1) == [1])
        print("TabSearchCheck passed")
    }
}
