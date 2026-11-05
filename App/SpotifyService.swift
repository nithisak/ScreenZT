// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SpotifyiOS
import UIKit

/// Now playing, artwork and controls from the installed Spotify app via Spotify's App Remote SDK.
/// Linking opens Spotify once to approve ScreenZT; Spotify then returns to screenzt://spotify-callback.
final class SpotifyService: NSObject, SPTAppRemoteDelegate, SPTAppRemotePlayerStateDelegate {
    static let clientID = "eec46ed593274efca412e8571862005d"
    static let redirect = URL(string: "screenzt://spotify-callback")!

    var onChange: (() -> Void)?
    var onLog: ((String) -> Void)?
    private(set) var playerState: SPTAppRemotePlayerState?
    private(set) var stateAt = Date()
    private(set) var artwork: CGImage?
    var isLinked: Bool { token != nil }
    var isConnected: Bool { remote.isConnected }

    private var artworkURI = ""
    private var failureLogged = false
    private var retry: Timer?
    private var token: String? {
        get { UserDefaults.standard.string(forKey: "spotifyToken") }
        set { UserDefaults.standard.set(newValue, forKey: "spotifyToken") }
    }
    /// Spotify's access token lasts one hour; after that every connect attempt fails.
    private var tokenAt: Date {
        get { Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "spotifyTokenAt")) }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: "spotifyTokenAt") }
    }
    private static let tokenLifetime: TimeInterval = 55 * 60
    var isExpired: Bool { token != nil && Date().timeIntervalSince(tokenAt) > Self.tokenLifetime }
    private lazy var remote: SPTAppRemote = {
        let config = SPTConfiguration(clientID: Self.clientID, redirectURL: Self.redirect)
        let remote = SPTAppRemote(configuration: config, logLevel: .error)
        remote.delegate = self
        return remote
    }()

    override init() {
        super.init()
        resume()
    }

    /// Connecting only works while the Spotify app is running, so keep trying quietly.
    func resume() {
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.connectIfPossible() }
    }

    func suspend() {
        retry?.invalidate(); retry = nil
        if remote.isConnected { remote.disconnect() }
    }

    func link() {
        remote.authorizeAndPlayURI("") { [weak self] canOpen in
            if !canOpen { self?.onLog?("Spotify app is not installed") }
        }
    }

    func unlink() {
        token = nil
        remote.disconnect()
        playerState = nil
        onLog?("Spotify unlinked")
        onChange?()
    }

    /// Returns true when the URL was Spotify's authorization callback.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard url.scheme == Self.redirect.scheme else { return false }
        let params = remote.authorizationParameters(from: url)
        if let accessToken = params?[SPTAppRemoteAccessTokenKey] {
            token = accessToken
            tokenAt = Date()
            renewing = false
            failureLogged = false
            onLog?("Spotify linked")
            connectIfPossible()
        } else if let error = params?[SPTAppRemoteErrorDescriptionKey] {
            onLog?("Spotify link failed: \(error)")
        }
        return true
    }

    func connectIfPossible() {
        guard let token, !remote.isConnected, !isExpired, !renewing else { return }
        remote.connectionParameters.accessToken = token
        remote.connect()
    }

    /// Call when the app comes to the foreground: an expired session is renewed by a quick
    /// hop to Spotify and back (no approval screen the second time).
    /// Renews an expired session by a quick hop to Spotify and back. Called when a ride
    /// starts (the dash connects) or from Media's Reconnect button — not on every app open.
    func refreshIfExpired() {
        guard isExpired, !remote.isConnected, !renewing else { return }
        onLog?("Spotify session expired — renewing via the Spotify app")
        // The old token would only fail; wait for the new one (or give up after a minute).
        renewing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.renewing = false }
        link()
    }
    private var renewing = false

    func playPause() {
        guard let state = playerState else { return }
        if state.isPaused { remote.playerAPI?.resume(nil) } else { remote.playerAPI?.pause(nil) }
    }
    func next() { remote.playerAPI?.skip(toNext: nil) }
    var isShuffling: Bool { playerState?.playbackOptions.isShuffling ?? false }
    var isRepeating: Bool { (playerState?.playbackOptions.repeatMode ?? .off) != .off }
    func setShuffle(_ on: Bool) { remote.playerAPI?.setShuffle(on, callback: nil) }
    func setRepeat(_ on: Bool) { remote.playerAPI?.setRepeatMode(on ? .context : .off, callback: nil) }
    func previous() { remote.playerAPI?.skip(toPrevious: nil) }

    // MARK: - SPTAppRemoteDelegate

    func appRemoteDidEstablishConnection(_ appRemote: SPTAppRemote) {
        failureLogged = false
        onLog?("Spotify connected")
        appRemote.playerAPI?.delegate = self
        appRemote.playerAPI?.subscribe(toPlayerState: { [weak self] _, error in
            if let error { self?.onLog?("Spotify subscribe failed: \(error.localizedDescription)") }
        })
    }

    func appRemote(_ appRemote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        // Usually Spotify isn't running (expired tokens are renewed by refreshIfExpired).
        if !failureLogged {
            failureLogged = true
            onLog?("Spotify not reachable (open Spotify, or re-link if this persists): \(error?.localizedDescription ?? "?")")
        }
    }

    func appRemote(_ appRemote: SPTAppRemote, didDisconnectWithError error: Error?) {
        playerState = nil
        onLog?("Spotify disconnected")
        onChange?()
    }

    // MARK: - SPTAppRemotePlayerStateDelegate

    func playerStateDidChange(_ playerState: SPTAppRemotePlayerState) {
        self.playerState = playerState
        stateAt = Date()
        let track = playerState.track
        if track.uri != artworkURI {
            artworkURI = track.uri
            artwork = nil
            remote.imageAPI?.fetchImage(forItem: track, with: CGSize(width: 240, height: 240)) { [weak self] image, _ in
                self?.artwork = (image as? UIImage)?.cgImage
                self?.onChange?()
            }
        }
        onChange?()
    }
}
