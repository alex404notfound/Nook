// Licensed under GPL-3.0. See LICENSE.

import Foundation
import NookSettings
import OSLog

/// Persist the choices made at quit, including inactive Spaces. Never discover
/// stores by scanning WebKit's directory, which also contains extension stores.
struct PendingQuitCleanup: Codable {
    enum Step: String, Codable, CaseIterable {
        case history = "Browsing history"
        case downloads = "Download history"
        case siteData = "Cookies and site data"
        case cache = "Cached files and pages"
    }

    var remaining: [Step]
    let storeIDs: Set<UUID>
    let exceptions: Set<String>

    init?(settings: ClearOnQuitSettings, storeIDs: Set<UUID>) {
        guard settings.enabled && settings.hasAnyCategory else { return nil }
        self.storeIDs = storeIDs
        exceptions = settings.siteData ? settings.exceptions : []
        remaining = Step.allCases.filter {
            switch $0 {
            case .history: return settings.history
            case .downloads: return settings.downloads
            case .siteData: return settings.siteData
            case .cache: return settings.cache
            }
        }
    }

    func save(to url: URL) throws {
        if remaining.isEmpty {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// The same driver handles a normal quit and recovery. It owns one attempt.
@MainActor
final class QuitCleanupRun {
    private var pending: PendingQuitCleanup
    private let file: URL
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    init(_ pending: PendingQuitCleanup, file: URL) {
        self.pending = pending
        self.file = file
    }

    /// WebKit callbacks aren't cancellable. A separate timer can still release
    /// AppKit, leaving unfinished work on disk. Only one path calls completion.
    func start(timeout: Duration = .seconds(12),
               perform: @escaping @MainActor (PendingQuitCleanup.Step) async throws -> Void,
               completion: @escaping ([PendingQuitCleanup.Step]) -> Void) {
        guard work == nil else { return }
        work = Task {
            for step in pending.remaining {
                guard !Task.isCancelled else { return }
                do {
                    try await perform(step)
                    try Task.checkCancellation()
                    var next = pending
                    next.remaining.removeAll { $0 == step }
                    try next.save(to: file)
                    pending = next
                } catch {
                    guard !Task.isCancelled else { return }
                    // Log only the category. Underlying errors can contain private paths.
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nook", category: "QuitCleanup")
                        .error("Could not finish clearing \(step.rawValue, privacy: .public)")
                }
            }
            guard !Task.isCancelled else { return }
            timer?.cancel()
            completion(pending.remaining)
        }
        timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            work?.cancel()
            completion(pending.remaining)
        }
    }
}
