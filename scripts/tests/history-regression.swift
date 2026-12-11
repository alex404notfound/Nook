import Foundation
import SwiftData

@main
struct HistoryRegression {
    static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let container = try ModelContainer(for: HistoryEntity.self, configurations: ModelConfiguration(url: url))
        if CommandLine.arguments.contains("seed") {
            let context = ModelContext(container)
            context.insert(HistoryEntity(url: "https://legacy.example", title: "Legacy"))
            try context.save()
            print("Seeded pre-index schema")
            return
        }
        let store = await Task.detached { HistoryStore(modelContainer: container) }.value
        let profile = UUID(), other = UUID()
        let now = Date()
        let legacy = URL(string: "https://legacy.example")!
        await store.addVisits([
            HistoryVisit(url: legacy, title: "Adopted", timestamp: now, tabId: nil, profileId: profile),
            HistoryVisit(url: legacy, title: "Other profile", timestamp: now, tabId: nil, profileId: other),
            HistoryVisit(url: legacy, title: "Old import", timestamp: now.addingTimeInterval(-1000), tabId: nil, profileId: profile)
        ])
        let all = await store.history(days: 7, profile: nil, offset: 0, limit: 100)
        precondition(all.entries.count == 2, "Nil-profile adoption must not merge another profile")
        let adopted = await store.history(days: 7, profile: profile, offset: 0, limit: 1)
        precondition(adopted.entries.count == 1 && !adopted.hasMore)
        precondition(adopted.entries[0].title == "Adopted" && adopted.entries[0].visitCount == 3)
        precondition(adopted.entries[0].lastVisited == now, "Old imports must preserve latest visit")
        let rows = (0..<1200).map { index in
            HistoryVisit(url: URL(string: "https://test.example/\(index)")!, title: "Café \(index)",
                         timestamp: now.addingTimeInterval(Double(index)), tabId: nil,
                         profileId: index.isMultiple(of: 2) ? profile : other)
        }
        await store.addVisits(rows)
        let page = await store.search(query: "CAFÉ", profile: profile, offset: 50, limit: 50)
        precondition(page.entries.count == 50 && page.hasMore)
        precondition(page.entries.first?.title == "Café 1098", "Profile filtering must precede pagination")
        let last = await store.search(query: "Café", profile: profile, offset: 550, limit: 50)
        precondition(last.entries.count == 50 && !last.hasMore)
        await store.clear(days: 0, profile: profile)
        let otherEntries = await store.history(days: 7, profile: other, offset: 0, limit: 1000)
        precondition(otherEntries.entries.count == 601, "Clearing one profile must preserve another")
        let stale = now.addingTimeInterval(-Double(HistoryManager.retentionDays + 1) * 86_400)
        await store.addVisits([HistoryVisit(url: URL(string: "https://stale.example")!, title: "Stale", timestamp: stale, tabId: nil, profileId: other)])
        let index = url.appendingPathExtension("sqlite")
        let manager = await MainActor.run { HistoryManager(context: ModelContext(container), profileId: profile, pageTextURL: index) }
        manager.addVisit(url: URL(string: "https://queued.example")!, title: "Queued", tabId: nil)
        let queued = await manager.searchHistory(query: "queued")
        precondition(queued.count == 1, "Reads must wait for queued writes")
        let pruned = await store.history(days: HistoryManager.retentionDays * 2, profile: other, offset: 0, limit: 1000)
        precondition(!pruned.entries.contains { $0.title == "Stale" }, "The launch prune must reach every space, not only the launch one")
        manager.addVisit(url: URL(string: "https://private.example")!, title: "Private", tabId: nil, isEphemeral: true)
        let privateRows = await manager.searchHistory(query: "private.example")
        precondition(privateRows.isEmpty)
        manager.importVisits([HistoryVisit(url: legacy, title: "Untagged", timestamp: now, tabId: nil, profileId: nil)])
        manager.recordPageText(url: legacy, title: "Legacy", body: "findable")
        _ = await manager.getHistory() // Wait for the queued page-text capture before checking the seed.
        let matches = await manager.searchPageText(query: "findable", limit: 1)
        precondition(!matches.isEmpty && FileManager.default.fileExists(atPath: index.path))
        manager.addVisit(url: legacy, title: "Pending", tabId: nil, profileId: other)
        manager.stopRecordingForQuit()
        try await manager.clearAllForQuit()
        manager.addVisit(url: legacy, title: "Late", tabId: nil)
        let remaining = await manager.getHistory()
        precondition(remaining.entries.isEmpty)
        let reopened = try ModelContainer(for: HistoryEntity.self, configurations: ModelConfiguration(url: url))
        let count = try ModelContext(reopened).fetchCount(FetchDescriptor<HistoryEntity>())
        precondition(count == 0 && !FileManager.default.fileExists(atPath: index.path))
        print("PASS: quit clear drains writes and removes page text and all profiles")
        print("PASS: index migration, profile isolation/adoption, batched writes, recency, localized paginated search, write ordering, incognito and retention across spaces")
    }
}
