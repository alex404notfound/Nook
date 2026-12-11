// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookSettings
import NookWeb
import WebKit

extension PendingQuitCleanup {
    static var file: URL {
        TabsController.defaultDirectory.deletingLastPathComponent().appendingPathComponent("PendingQuitCleanup.json")
    }
}

@MainActor
final class QuitCleanup {
    private let pending: PendingQuitCleanup
    private let history: HistoryManager?
    private let live: [UUID: WKWebsiteDataStore]
    private let run: QuitCleanupRun

    init(_ pending: PendingQuitCleanup, history: HistoryManager? = nil,
         live: [UUID: WKWebsiteDataStore] = [:]) {
        self.pending = pending
        run = QuitCleanupRun(pending, file: PendingQuitCleanup.file)
        self.history = history
        self.live = live
    }

    func start(completion: @escaping ([PendingQuitCleanup.Step]) -> Void) {
        run.start(perform: perform, completion: completion)
    }

    private func perform(_ step: PendingQuitCleanup.Step) async throws {
        switch step {
        case .history:
            let manager = history ?? HistoryManager(
                context: Persistence.shared.container.mainContext,
                pageTextURL: TabsController.defaultDirectory.deletingLastPathComponent()
                    .appendingPathComponent("History/page-text.sqlite"))
            try await manager.clearAllForQuit()
        case .downloads:
            try await DownloadHistoryStore.clear()
        case .siteData, .cache:
            for id in pending.storeIDs {
                try Task.checkCancellation()
                let store = live[id] ?? WKWebsiteDataStore(forIdentifier: id)
                try await clean(store, id: id, step: step)
            }
            try Task.checkCancellation()
            try await clean(.default(), id: nil, step: step)
        }
    }

    private func clean(_ store: WKWebsiteDataStore, id: UUID?, step: PendingQuitCleanup.Step) async throws {
        if step == .cache {
            await QuitWebsiteData.clearCache(in: store)
        } else {
            try await QuitWebsiteData.clearSites(in: store, archive: id.map { Profile.sessionCookiesURL(for: $0) },
                                                 live: id.flatMap { live[$0] } != nil, exceptions: pending.exceptions)
        }
    }
}
