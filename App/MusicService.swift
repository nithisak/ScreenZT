// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import MediaPlayer
import UIKit

/// Now-playing info for the dash, from the first source that has a song:
/// 1. Spotify (App Remote SDK) once linked.
/// 2. The system music player (Apple Music / local library).
/// Other apps (YouTube, …) can't be read with public APIs. Synced lyrics come from LRCLIB
/// when enabled (compiled out of App Store builds, see LyricsService.isAvailable).
final class MusicService: ObservableObject {
    enum Source: String { case none = "—", spotify = "Spotify", appleMusic = "Apple Music" }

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
    /// Off: no polling, no Spotify link, no lyrics downloads and nothing on the dash, for
    /// rides without music (saves a little battery and data).
    @Published var enabled = UserDefaults.standard.object(forKey: "musicEnabled") as? Bool ?? true {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "musicEnabled")
            onLog?(enabled ? "Music on" : "Music off")
            if enabled { resume() } else { suspend(); clearNowPlaying() }
        }
    }
    var onLog: ((String) -> Void)?
    /// Spotify linked and the last music actually played came from it.
    var usesSpotify: Bool {
        spotify.isLinked && (UserDefaults.standard.string(forKey: "lastPlayedSource") ?? Source.spotify.rawValue) == Source.spotify.rawValue
    }
    /// The hour-long Spotify session ran out; Media offers to renew it.
    @Published private(set) var spotifyExpired = false

    let spotify = SpotifyService()
    private let lyrics = LyricsService()
    private let player = MPMusicPlayerController.systemMusicPlayer
    private let state: DashState
    private var timer: Timer?
    private var observing = false
    private var artworkKey = ""
    private var artwork: CGImage?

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
        guard enabled, timer == nil else { return }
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

    /// Clears the phone's now-playing card too when music is switched off.
    private func clearNowPlaying() {
        title = ""; artist = ""; isPlaying = false; artworkImage = nil
        hasLyrics = false; lyricLines = []; source = .none
    }

    func requestAccess() {
        MPMediaLibrary.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.access = status
                if status == .authorized { self?.observeAppleMusic(); self?.refresh() }
            }
        }
    }

    func playPause() {
        if source == .spotify { spotify.playPause() } else if isPlaying { player.pause() } else { player.play() }
        refreshSoon()
    }
    func next() {
        if source == .spotify { spotify.next() } else { player.skipToNextItem() }
        refreshSoon()
    }
    func previous() {
        if source == .spotify { spotify.previous() } else { player.skipToPreviousItem() }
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
        // Apple Music notifications and Spotify callbacks still arrive while switched off.
        guard enabled else { return }
        if spotifyLinked != spotify.isLinked { spotifyLinked = spotify.isLinked }
        if spotifyConnected != spotify.isConnected { spotifyConnected = spotify.isConnected }
        if spotifyExpired != spotify.isExpired { spotifyExpired = spotify.isExpired }
        if spotify.isConnected, let s = spotify.playerState, !s.track.name.isEmpty {
            publish(.spotify, title: s.track.name, artist: s.track.artist.name, artwork: spotify.artwork,
                    playing: !s.isPaused, duration: Double(s.track.duration) / 1000,
                    position: Double(s.playbackPosition) / 1000, at: spotify.stateAt)
            return
        }
        refreshAppleMusic()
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
        // Remember what the rider actually plays (not the Apple Music fallback shown while
        // Spotify is unreachable), to decide whether renewing Spotify is worth a hop.
        if playing, source != .none, UserDefaults.standard.string(forKey: "lastPlayedSource") != source.rawValue {
            UserDefaults.standard.set(source.rawValue, forKey: "lastPlayedSource")
        }
        if artwork !== artworkImage?.cgImage { artworkImage = artwork.map { UIImage(cgImage: $0) } }
        let lines = LyricsService.isAvailable && showLyrics && !title.isEmpty ? lyrics.lines(title: title, artist: artist, duration: duration) : nil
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
