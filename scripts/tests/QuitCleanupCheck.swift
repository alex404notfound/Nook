// Licensed under GPL-3.0. See LICENSE.
import Foundation
import NookSettings

@main
struct QuitCleanupCheck {
    enum TestError: Error { case interrupted }

    @MainActor static func main() async throws {
        let service = NookSettingsService()
        var choices = service.clearOnQuit
        precondition(!choices.enabled && choices.history && choices.siteData && choices.cache && !choices.downloads)
        let ids: Set<UUID> = [UUID(), UUID()]
        precondition(PendingQuitCleanup(settings: choices, storeIDs: ids) == nil)
        choices.enabled = true
        choices.downloads = true
        choices.exceptions = ["example.com"]
        service.clearOnQuit = choices
        precondition(NookSettingsService().clearOnQuit == choices)
        service.clearOnQuit.enabled = false
        precondition(NookSettingsService().clearOnQuit.exceptions == choices.exceptions)
        service.clearOnQuit.enabled = true
        service.clearOnQuit.downloads = false
        service.clearOnQuit.siteData = false
        service.clearOnQuit.history = false
        service.clearOnQuit.cache = false
        precondition(!NookSettingsService().clearOnQuit.enabled)
        for step in PendingQuitCleanup.Step.allCases {
            var one = choices
            one.history = step == .history
            one.downloads = step == .downloads
            one.siteData = step == .siteData
            one.cache = step == .cache
            precondition(PendingQuitCleanup(settings: one, storeIDs: ids)?.remaining == [step])
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("test.json")
        let request = PendingQuitCleanup(settings: choices, storeIDs: ids)!
        try request.save(to: file)
        let first = QuitCleanupRun(request, file: file)
        var calls: [PendingQuitCleanup.Step] = []
        await withCheckedContinuation { done in
            first.start(perform: { step in
                calls.append(step)
                if step == .siteData { throw TestError.interrupted }
            }) { remaining in
                precondition(remaining == [.siteData])
                done.resume()
            }
            first.start(perform: { _ in fatalError("duplicate work") }) { _ in fatalError("duplicate callback") }
        }
        precondition(calls == request.remaining)
        let saved = try JSONDecoder().decode(PendingQuitCleanup.self, from: Data(contentsOf: file))
        precondition(saved.remaining == [.siteData] && saved.storeIDs == ids && saved.exceptions == choices.exceptions)

        var replies = 0
        var delayed: CheckedContinuation<Void, Never>?
        await withCheckedContinuation { done in
            QuitCleanupRun(saved, file: file).start(timeout: .milliseconds(40), perform: { _ in
                await withCheckedContinuation { delayed = $0 }
            }) { remaining in
                replies += 1
                precondition(remaining == [.siteData])
                done.resume()
            }
        }
        delayed?.resume()
        try await Task.sleep(for: .milliseconds(20))
        precondition(replies == 1 && FileManager.default.fileExists(atPath: file.path))
        await withCheckedContinuation { done in
            QuitCleanupRun(saved, file: file).start(perform: { step in
                precondition(step == .siteData)
            }) { remaining in
                precondition(remaining.isEmpty)
                done.resume()
            }
        }
        precondition(!FileManager.default.fileExists(atPath: file.path))
        print("QuitCleanupCheck passed")
    }
}
