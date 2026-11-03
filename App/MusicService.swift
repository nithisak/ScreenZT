// SPDX-License-Identifier: AGPL-3.0-or-later
import MediaPlayer
import UIKit

/// Now-playing info for the dash, from the first source that has a song:
/// 1. Spotify (App Remote SDK) once linked.
/// 2. System-wide now playing via the private MediaRemote framework — blocked for
///    third-party apps on recent iOS, kept because it fails quietly.
/// 3. The system music player (Apple Music / local library).
/// Synced lyrics are looked up on LRCLIB when enabled.
final class MusicService: ObservableObject {
    enum Source: String { case none = "—", spotify = "Spotify", system = "All apps", appleMusic = "Apple Music" }

    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var isPlaying = false
    @Published private(set) var source = Source.none
    @Published private(set) var artworkImage: UIImage?
    @Published private(set) var access = MPMediaLibrary.authorizationStatus()
    @Published private(set) var spotifyLinked = false
    @Published private(set) var spotifyConnected = false
    @Published private(set) var hasLyrics = false
    @Published private(set) var lyricLines: [LyricLine] = []
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var shuffle = false
    @Published private(set) var repeatOn = false
    private var position: TimeInterval = 0
    private var positionAt = Date()
    @Published var showLyrics = UserDefaults.standard.object(forKey: "showLyrics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showLyrics, forKey: "showLyrics"); refresh() }
    }
    var onLog: ((String) -> Void)?

    let spotify = SpotifyService()
    private let lyrics = LyricsService()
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
        spotify.onChange = { [weak self] in self?.refresh() }
        spotify.onLog = { [weak self] text in self?.onLog?(text) }
        lyrics.onUpdate = { [weak self] in self?.refresh() }
        lyrics.onLog = { [weak self] text in self?.onLog?(text) }
        if access == .authorized { observeAppleMusic() }
        resume()
    }

    /// Notifications can be coalesced while backgrounded; poll as well.
    func resume() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        spotify.resume()
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// "Stop everything": no polling, no Spotify link, nothing on the dash.
    func suspend() {
        timer?.invalidate(); timer = nil
        spotify.suspend()
        state.update { $0.music = nil }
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
        switch source {
        case .spotify: spotify.playPause()
        case .system: _ = Self.sendCommand?(2, nil)
        default: if isPlaying { player.pause() } else { player.play() }
        }
        refreshSoon()
    }
    func next() {
        switch source {
        case .spotify: spotify.next()
        case .system: _ = Self.sendCommand?(4, nil)
        default: player.skipToNextItem()
        }
        refreshSoon()
    }
    func previous() {
        switch source {
        case .spotify: spotify.previous()
        case .system: _ = Self.sendCommand?(5, nil)
        default: player.skipToPreviousItem()
        }
        refreshSoon()
    }

    /// Shuffle / repeat are only available through Spotify.
    var canShuffle: Bool { source == .spotify }
    func toggleShuffle() { spotify.setShuffle(!shuffle); refreshSoon() }
    func toggleRepeat() { spotify.setRepeat(!repeatOn); refreshSoon() }

    func elapsed(at now: Date) -> TimeInterval {
        isPlaying ? position + now.timeIntervalSince(positionAt) : position
    }

    func currentLyric(at now: Date) -> String? {
        let t = elapsed(at: now) + 0.3
        return lyricLines.last(where: { $0.time <= t })?.text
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
        if spotifyLinked != spotify.isLinked { spotifyLinked = spotify.isLinked }
        if spotifyConnected != spotify.isConnected { spotifyConnected = spotify.isConnected }
        if spotify.isConnected, let s = spotify.playerState, !s.track.name.isEmpty {
            publish(.spotify, title: s.track.name, artist: s.track.artist.name, artwork: spotify.artwork,
                    playing: !s.isPaused, duration: Double(s.track.duration) / 1000,
                    position: Double(s.playbackPosition) / 1000, at: spotify.stateAt)
            return
        }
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
        let key = "system|\(title)|\(artist)"
        if key != artworkKey {
            artworkKey = key
            artwork = (info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data).flatMap { UIImage(data: $0)?.cgImage }
        }
        publish(.system, title: title, artist: artist, artwork: artwork, playing: rate > 0,
                duration: info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double ?? 0,
                position: info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double ?? 0,
                at: info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date ?? Date())
    }

    private func refreshAppleMusic() {
        guard access == .authorized, let item = player.nowPlayingItem, let title = item.title, !title.isEmpty else {
            publish(.none, title: "", artist: "", artwork: nil, playing: false, duration: 0, position: 0, at: Date())
            return
        }
        let artist = item.artist ?? ""
        let key = "music|\(title)|\(artist)"
        if key != artworkKey {
            artworkKey = key
            artwork = item.artwork?.image(at: CGSize(width: 240, height: 240))?.cgImage
        }
        let position = player.currentPlaybackTime
        publish(.appleMusic, title: title, artist: artist, artwork: artwork,
                playing: player.playbackState == .playing, duration: item.playbackDuration,
                position: position.isFinite ? position : 0, at: Date())
    }

    private func publish(_ source: Source, title: String, artist: String, artwork: CGImage?, playing: Bool,
                         duration: TimeInterval, position: TimeInterval, at: Date) {
        if source != self.source {
            if source != .none { onLog?("Music source: \(source.rawValue)") }
            self.source = source
        }
        if title != self.title { self.title = title }
        if artist != self.artist { self.artist = artist }
        if playing != isPlaying { isPlaying = playing }
        if artwork !== artworkImage?.cgImage { artworkImage = artwork.map { UIImage(cgImage: $0) } }
        let lines = showLyrics && !title.isEmpty ? lyrics.lines(title: title, artist: artist, duration: duration) : nil
        if (lines != nil) != hasLyrics { hasLyrics = lines != nil }
        if (lines?.count ?? 0) != lyricLines.count || lines?.first?.text != lyricLines.first?.text {
            lyricLines = lines ?? []
        }
        if abs(duration - self.duration) > 0.5 { self.duration = duration }
        self.position = position
        self.positionAt = at
        let shuffling = source == .spotify && spotify.isShuffling
        let repeating = source == .spotify && spotify.isRepeating
        if shuffling != shuffle { shuffle = shuffling }
        if repeating != repeatOn { repeatOn = repeating }
        let music = title.isEmpty ? nil
            : DashMusic(title: title, artist: artist, artwork: artwork, isPlaying: playing, duration: duration,
                        position: position, positionAt: at, lyrics: lines)
        state.update { $0.music = music }
    }
}
