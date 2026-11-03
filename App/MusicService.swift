// SPDX-License-Identifier: AGPL-3.0-or-later
import MediaPlayer
import UIKit

/// Now-playing info and controls for the system music player (Apple Music / local library).
/// iOS gives no public access to other apps' now-playing metadata (e.g. Spotify).
final class MusicService: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var access = MPMediaLibrary.authorizationStatus()

    private let player = MPMusicPlayerController.systemMusicPlayer
    private let state: DashState
    private var timer: Timer?
    private var started = false

    init(state: DashState) {
        self.state = state
        if access == .authorized { begin() }
    }

    func requestAccess() {
        MPMediaLibrary.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.access = status
                if status == .authorized { self?.begin() }
            }
        }
    }

    func playPause() {
        if isPlaying { player.pause() } else { player.play() }
        refresh()
    }
    func next() { player.skipToNextItem(); refresh() }
    func previous() { player.skipToPreviousItem(); refresh() }

    private func begin() {
        guard !started else { return }
        started = true
        player.beginGeneratingPlaybackNotifications()
        let names: [Notification.Name] = [.MPMusicPlayerControllerNowPlayingItemDidChange,
                                          .MPMusicPlayerControllerPlaybackStateDidChange]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: player, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
        // Notifications can be coalesced while backgrounded; poll as a fallback.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        let item = player.nowPlayingItem
        let newTitle = item?.title ?? ""
        let newArtist = item?.artist ?? ""
        let playing = player.playbackState == .playing
        if newTitle != title { title = newTitle }
        if newArtist != artist { artist = newArtist }
        if playing != isPlaying { isPlaying = playing }
        let artwork = item?.artwork?.image(at: CGSize(width: 240, height: 240))?.cgImage
        let duration = item?.playbackDuration ?? 0
        let position = player.currentPlaybackTime
        let progress = duration > 0 && position.isFinite ? min(1, max(0, position / duration)) : nil
        let music = newTitle.isEmpty ? nil
            : DashMusic(title: newTitle, artist: newArtist, artwork: artwork, isPlaying: playing, progress: progress)
        state.update { $0.music = music }
    }
}
