// Licensed under GPL-3.0. See LICENSE.

import MediaPlayer
import NookWeb
import Observation

/// Publishes the browser's playback to macOS so it can route media keys to Nook.
@MainActor
final class SystemMediaControls {
    private struct Playback: Equatable {
        let tabID: UUID
        let title: String
        let isPlaying: Bool
    }

    private weak var tabs: TabsController?
    private weak var target: PageSession?
    private var targetURL: URL?
    private var publishedPlayback: Playback?
    private let mediaControls: MediaControlsManager
    private var commandTargets: [(MPRemoteCommand, Any)] = []

    init(browserManager: BrowserManager) {
        tabs = browserManager.tabs
        mediaControls = MediaControlsManager(browserManager: browserManager)

        let commands = MPRemoteCommandCenter.shared()
        register(commands.togglePlayPauseCommand, playing: nil)
        register(commands.playCommand, playing: true)
        register(commands.pauseCommand, playing: false)
        observePlayback()
    }

    private func register(_ command: MPRemoteCommand, playing: Bool?) {
        command.isEnabled = false
        let token = command.addTarget { [weak self] _ in
            guard self != nil else { return .noActionableNowPlayingItem }
            Task { @MainActor [weak self] in
                guard let self, let tab = target, !tab.isUnloaded else { return }
                _ = await mediaControls.playPause(tab: tab, playing: playing)
            }
            return .success
        }
        commandTargets.append((command, token))
    }

    private func observePlayback() {
        let playback = withObservationTracking {
            currentPlayback()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observePlayback() }
        }
        guard playback != publishedPlayback else { return }
        publishedPlayback = playback
        for (command, _) in commandTargets {
            command.isEnabled = playback != nil
        }

        let info = MPNowPlayingInfoCenter.default()
        if let playback {
            info.nowPlayingInfo = [
                MPMediaItemPropertyTitle: playback.title,
                MPNowPlayingInfoPropertyPlaybackRate: playback.isPlaying ? 1.0 : 0.0
            ]
            info.playbackState = playback.isPlaying ? .playing : .paused
        } else {
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
        }
    }

    private func currentPlayback() -> Playback? {
        guard let tabs else { return nil }
        let sessions = tabs.sessions
        let playing = sessions.filter {
            !$0.isUnloaded && !$0.isAgentPage && !$0.isAudioMuted && ($0.hasAudioContent || $0.hasPlayingAudio)
        }
        let selected = tabs.activeWindowSession
        if let active = playing.first(where: { $0 === selected })
            ?? playing.first(where: { $0 === target }) ?? playing.first {
            target = active
            targetURL = active.url
            return playback(for: active, isPlaying: true)
        }
        // Keep routing to the paused tab so a second press can resume playback.
        if let target, sessions.contains(where: { $0 === target }), !target.isUnloaded, targetURL == target.url {
            return playback(for: target, isPlaying: false)
        }
        target = nil
        targetURL = nil
        return nil
    }

    private func playback(for tab: PageSession, isPlaying: Bool) -> Playback {
        Playback(tabID: tab.itemID, title: tab.isPrivate || tab.title.isEmpty ? "Nook" : tab.title, isPlaying: isPlaying)
    }

    deinit {
        for (command, token) in commandTargets {
            command.removeTarget(token)
        }
    }
}
