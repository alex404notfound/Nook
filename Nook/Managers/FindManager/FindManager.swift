// Licensed under GPL-3.0. See LICENSE.
//
//  FindManager.swift
//  Nook
//
//  Created by Jonathan Caudill on 28/12/2024.
//

import Foundation
import SwiftUI
import NookWeb

@MainActor
final class FindManager: ObservableObject {
    @Published private(set) var windowID: UUID?
    @Published private(set) var searchText = ""
    @Published private(set) var matchCount = 0
    @Published private(set) var currentMatchIndex = 0
    @Published private(set) var isSearching = false

    var isFindBarVisible: Bool { windowID != nil }
    private weak var currentSession: PageSession?
    private var pendingSearch: Task<Void, Never>?
    private var revision = 0

    func showFindBar(for session: PageSession?, in windowID: UUID) {
        reset()
        currentSession = session
        self.windowID = windowID
    }

    func hideFindBar() {
        windowID = nil
        reset()
        currentSession = nil
    }

    func updateCurrentSession(_ session: PageSession?) {
        guard isFindBarVisible, session !== currentSession else { return }
        let text = searchText
        reset()
        currentSession = session
        if !text.isEmpty { search(for: text) }
    }

    func search(for text: String) {
        guard isFindBarVisible, searchText != text else { return }
        guard !text.isEmpty else { reset(); return }
        cancelPendingSearch()
        searchText = text
        matchCount = 0
        currentMatchIndex = 0
        guard currentSession != nil else { return }
        isSearching = true
        pendingSearch = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            self?.runSearch()
        }
    }

    func findNext() { move(forward: true) }
    func findPrevious() { move(forward: false) }

    private func move(forward: Bool) {
        guard let session = currentSession, !searchText.isEmpty else { return }
        if pendingSearch != nil {
            // Enter during the debounce interval searches the new text immediately.
            pendingSearch?.cancel()
            runSearch()
            return
        }
        if forward {
            session.findNextInPage(completion: completion())
        } else {
            session.findPreviousInPage(completion: completion())
        }
    }

    private func runSearch() {
        pendingSearch = nil
        guard let session = currentSession else { isSearching = false; return }
        session.findInPage(searchText, completion: completion())
    }

    private func completion() -> PageSession.FindCompletion {
        revision += 1
        return { [weak self, revision] result in
            guard let self, self.revision == revision else { return }
            self.isSearching = false
            let (count, index) = (try? result.get()) ?? (0, 0)
            self.matchCount = count
            self.currentMatchIndex = index
        }
    }

    private func cancelPendingSearch() {
        revision += 1
        pendingSearch?.cancel()
        pendingSearch = nil
    }

    private func reset() {
        cancelPendingSearch()
        if !searchText.isEmpty { currentSession?.clearFindInPage() }
        searchText = ""
        matchCount = 0
        currentMatchIndex = 0
        isSearching = false
    }
}
