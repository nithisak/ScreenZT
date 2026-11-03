// SPDX-License-Identifier: AGPL-3.0-or-later
import MediaPlayer
import UIKit

/// Now-playing info for the dash.
///
/// 1. Tries the system-wide now-playing info (the lock-screen player: YouTube, Spotify, …)
///    through the private MediaRemote framework. Not App Store-safe and may be blocked on
///    newer iOS versions; sideloaded builds can try it, and it fails quietly.
/// 2. Falls back to the system music player (Apple Music / local library), which needs
///    media-library permission.
final class MusicService: ObservableObject {
    enum Source: String { case none = "—", system = "All apps", appleMusic = "Apple Music" }

    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var source = Source.none
    @Published private(set) var access = MPMediaLibrary.authorizationStatus()
    var onLog: ((String) -> Void)?

    private let player = MPMusicPlayerController.systemMusicPlayer
    private let state: DashState
    private var timer: Timer?
    private var observing = false
    private var reportedSystem = false
    private var artworkKey = ""
    private var artwork: CGImage?

    private typealias GetInfo = @convention(c) (DispatchQueue, @escaping @convention(block) (CFDictionary?) -> Void) -> Void
    private typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> Bool
    private static let mediaRemote = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
    private static let getInfo: GetInfo? = mediaRemote.flatMap { dlsym($0, "MRMediaRemoteGetNowPlayingInfo") }
        .map { unsafeBitCast($0, to: GetInfo.self) }
    private static let sendCommand: SendCommand? = mediaRemote.flatMap { dlsym($0, "MRMediaRemoteSendCommand") }
        .map { unsafeBitCast($0, to: SendCommand.self) }

    init(state: DashState) {
        self.state = state
        if access == .authorized { observeAppleMusic() }
        // Notifications can be coalesced while backgrounded; poll as well.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func requestAccess() {
        MPMediaLibrary.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.access = status
                if status == .authorized { self?.observeAppleMusic(); self?.refresh() }
            }
        }
    }

    // MediaRemote command ids: 2 toggle play/pause, 4 next, 5 previous.
    func playPause() {
        if source == .system, let send = Self.sendCommand { _ = send(2, nil) }
        else if isPlaying { player.pause() } else { player.play() }
        refreshSoon()
    }
    func next() {
        if source == .system, let send = Self.sendCommand { _ = send(4, nil) } else { player.skipToNextItem() }
        refreshSoon()
    }
    func previous() {
        if source == .system, let send = Self.sendCommand { _ = send(5, nil) } else { player.skipToPreviousItem() }
        refreshSoon()
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }

    private func observeAppleMusic() {
        guard !observing else { return }
        observing = true
        player.beginGeneratingPlaybackNotifications()
        let names: [Notification.Name] = [.MPMusicPlayerControllerNowPlayingItemDidChange,
                                          .MPMusicPlayerControllerPlaybackStateDidChange]
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: player, queue: .main) { [weak self] _ in
                self?.refresh()
            }
        }
    }

    private func refresh() {
        guard let getInfo = Self.getInfo else {
            if !reportedSystem { reportedSystem = true; onLog?("MediaRemote unavailable — Apple Music only") }
            refreshAppleMusic()
            return
        }
        getInfo(DispatchQueue.main) { [weak self] info in self?.apply(system: info as? [String: Any]) }
    }

    private func apply(system info: [String: Any]?) {
        let title = info?["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? ""
        guard !title.isEmpty, let info else {
            refreshAppleMusic()
            return
        }
        if !reportedSystem { reportedSystem = true; onLog?("Now playing from all apps (MediaRemote) works") }
        let artist = info["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? ""
        let rate = info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 0
        let duration = info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double ?? 0
        var elapsed = info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double ?? 0
        if let stamp = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date, rate > 0 {
            elapsed += Date().timeIntervalSince(stamp) * rate
        }
        let key = "system|\(title)|\(artist)"
        if key != artworkKey {
            artworkKey = key
            artwork = (info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data).flatMap { UIImage(data: $0)?.cgImage }
        }
        publish(.system, title: title, artist: artist, playing: rate > 0,
                progress: duration > 0 ? min(1, max(0, elapsed / duration)) : nil)
    }

    private func refreshAppleMusic() {
        guard access == .authorized, let item = player.nowPlayingItem, let title = item.title, !title.isEmpty else {
            publish(.none, title: "", artist: "", playing: false, progress: nil)
            return
        }
        let artist = item.artist ?? ""
        let key = "music|\(title)|\(artist)"
        if key != artworkKey {
            artworkKey = key
            artwork = item.artwork?.image(at: CGSize(width: 240, height: 240))?.cgImage
        }
        let duration = item.playbackDuration
        let position = player.currentPlaybackTime
        publish(.appleMusic, title: title, artist: artist, playing: player.playbackState == .playing,
                progress: duration > 0 && position.isFinite ? min(1, max(0, position / duration)) : nil)
    }

    private func publish(_ source: Source, title: String, artist: String, playing: Bool, progress: Double?) {
        if source != self.source {
            if source != .none { onLog?("Music source: \(source.rawValue)") }
            self.source = source
        }
        if title != self.title { self.title = title }
        if artist != self.artist { self.artist = artist }
        if playing != isPlaying { isPlaying = playing }
        let music = title.isEmpty ? nil
            : DashMusic(title: title, artist: artist, artwork: artwork, isPlaying: playing, progress: progress)
        state.update { $0.music = music }
    }
}
