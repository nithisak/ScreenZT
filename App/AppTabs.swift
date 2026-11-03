// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SwiftUI
import MapKit

// MARK: - Home

struct HomeView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var nav: NavigationEngine
    @ObservedObject var music: MusicService
    @Binding var tab: AppTab

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HeroCard(model: model, nav: nav)
                if let reason = model.powerSaver {
                    Label("Power saver on — \(reason). Fewer frames, 2D map.", systemImage: "leaf.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.yellow)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                }
                QuickToggles(model: model, nav: nav, music: music)
                HomeRow(icon: "location.north.line.fill", title: "Navigation",
                        subtitle: nav.destination?.name.map { "To \($0)" } ?? "Stream maps to dashboard") { tab = .navigation }
                HomeRow(icon: "music.note", title: "Media",
                        subtitle: music.title.isEmpty ? "Stream music & lyrics" : music.title) { tab = .media }
                NavigationLink { StatusView(model: model, music: music, nav: nav) } label: {
                    HomeRowLabel(icon: "chart.bar.fill", title: "Status", subtitle: "Bike & connection info")
                }
                .buttonStyle(.plain)
                Text("Ride parked when changing settings. ScreenZT does not modify the motorcycle and is not a certified navigation or safety system.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .principal) { BrandTitle() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }
}

/// "ZT ScreenZT" wordmark for the navigation bar.
struct BrandTitle: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("Logo").resizable().frame(width: 26, height: 26).clipShape(RoundedRectangle(cornerRadius: 6))
            (Text("Screen").foregroundStyle(.white) + Text("ZT").foregroundStyle(Theme.accent))
                .font(.system(size: 19, weight: .heavy, design: .rounded).italic())
        }
    }
}

/// Connection hero: logo, live status pill, one big button, and Stop everything.
struct HeroCard: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        let (dot, label): (Color, String) = {
            switch model.link {
            case .off: return (.gray, model.stopped ? "Stopped" : "Not connected")
            case .searching: return (Theme.yellow, "Looking for the bike…")
            case .connected: return (Theme.good, "Connected")
            }
        }()
        VStack(spacing: 16) {
            Image("Logo")
                .resizable()
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .shadow(color: Theme.accent.opacity(model.link == .connected ? 0.45 : 0.15), radius: 18)
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 10, height: 10)
                    .symbolEffect(.pulse, isActive: model.link == .searching)
                Text(label).font(.subheadline.bold())
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Theme.background.opacity(0.6), in: Capsule())
            .overlay(Capsule().stroke(dot.opacity(0.5), lineWidth: 1))
            Text(hint).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)

            Button {
                if model.isRunning { model.disconnect() } else { model.connect() }
            } label: {
                Label(model.isRunning ? "Disconnect" : "Connect to dash",
                      systemImage: model.isRunning ? "stop.fill" : "link")
                    .font(.headline)
                    .foregroundStyle(model.isRunning ? Color.white : Color.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isRunning ? Color.red.opacity(0.75) : Theme.accent)

            if model.isActive {
                Button(role: .destructive) { model.stopEverything() } label: {
                    Label("Stop everything", systemImage: "power").font(.subheadline.bold()).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [Theme.teal.opacity(0.28), Theme.surface, Theme.surface],
                           startPoint: .topTrailing, endPoint: .bottomLeading),
            in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.white.opacity(0.06), lineWidth: 1))
        .animation(.easeInOut, value: model.link)
    }

    private var hint: String {
        switch model.link {
        case .off:
            return model.stopped ? "GPS and music are off. Tap Connect to start again."
                : model.autoConnect ? "Auto-connect is on — switch the bike on." : "Switch the bike on, then tap Connect."
        case .searching: return "Bike on, pairing screen open, iPhone on the bike's Wi-Fi."
        case .connected: return "You can lock the iPhone — the dash keeps updating."
        }
    }
}

struct HomeRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { HomeRowLabel(icon: icon, title: title, subtitle: subtitle) }
            .buttonStyle(.plain)
    }
}

struct HomeRowLabel: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .contentShape(Rectangle())
    }
}

// MARK: - Navigation

struct NavigationTab: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var nav: NavigationEngine
    @ObservedObject var music: MusicService
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let live = nav.liveNav {
                        TurnCard(nav: live)
                        TripStats(nav: live)
                    }
                    Map(position: $camera) {
                        UserAnnotation()
                        if let line = nav.routeLine {
                            MapPolyline(line).stroke(Theme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                        }
                        if let destination = nav.destination {
                            Marker(destination.name ?? "Destination", coordinate: destination.placemark.coordinate)
                                .tint(Theme.yellow)
                        }
                    }
                    .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                        MapPitchToggle()
                    }
                    .frame(height: nav.isNavigating ? 300 : 200)
                    .clipShape(RoundedRectangle(cornerRadius: 20))

                    NavigationPanel(nav: nav, onNavigate: { model.navigate(to: $0) }, onStop: { model.stopNavigation() })
                        .panel()
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Navigation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
    }
}

/// Yellow-outlined next-turn card, matching the dash.
struct TurnCard: View {
    let nav: DashNav

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: nav.maneuver.symbol)
                .font(.system(size: 40, weight: .bold))
                .frame(width: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(DashRenderer.distanceText(nav.distanceToTurn))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                Text(nav.instruction).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.yellow, lineWidth: 2.5))
    }
}

struct TripStats: View {
    let nav: DashNav

    var body: some View {
        let minutes = max(1, Int((nav.remainingTime / 60).rounded()))
        HStack {
            stat(DashRenderer.distanceText(nav.remaining), "remaining")
            Divider().frame(height: 28)
            stat(DashRenderer.etaFormatter.string(from: nav.eta), "arrival")
            Divider().frame(height: 28)
            stat(minutes >= 60 ? "\(minutes / 60) h \(minutes % 60)" : "\(minutes) min", "left")
        }
        .padding(.vertical, 12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MiniPlayer: View {
    @ObservedObject var music: MusicService

    var body: some View {
        if !music.title.isEmpty {
            HStack(spacing: 12) {
                Artwork(image: music.artworkImage).frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.title).font(.subheadline.bold()).lineLimit(1)
                    Text(music.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { music.previous() } label: { Image(systemName: "backward.fill") }
                Button { music.playPause() } label: {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                }
                .padding(.horizontal, 8)
                Button { music.next() } label: { Image(systemName: "forward.fill") }
            }
            .foregroundStyle(.white)
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        }
    }
}

struct Artwork: View {
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white.opacity(0.06))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Media

struct MediaTab: View {
    @ObservedObject var music: MusicService

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Artwork(image: music.artworkImage)
                        .frame(width: 260, height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                        .padding(.top, 8)

                    VStack(spacing: 4) {
                        Text(music.title.isEmpty ? "Nothing playing" : music.title)
                            .font(.title3.bold()).multilineTextAlignment(.center)
                        Text(music.title.isEmpty ? "Play Spotify or Apple Music" : music.artist)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }

                    if !music.title.isEmpty {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            let elapsed = music.elapsed(at: context.date)
                            VStack(spacing: 10) {
                                if music.showLyrics, let line = music.currentLyric(at: context.date), !line.isEmpty {
                                    Text(line).font(.headline).foregroundStyle(Theme.accent)
                                        .multilineTextAlignment(.center).lineLimit(2)
                                        .animation(.easeInOut, value: line)
                                }
                                ProgressView(value: music.duration > 0 ? min(1, elapsed / music.duration) : 0)
                                    .tint(Theme.accent)
                                HStack {
                                    Text(Self.time(elapsed))
                                    Spacer()
                                    Text(Self.time(music.duration))
                                }
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 44) {
                            Button { music.previous() } label: { Image(systemName: "backward.end.fill").font(.title) }
                            Button { music.playPause() } label: {
                                ZStack {
                                    Circle().stroke(Theme.accent, lineWidth: 3).frame(width: 78, height: 78)
                                        .shadow(color: Theme.accent.opacity(0.5), radius: 10)
                                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.accent)
                                }
                            }
                            Button { music.next() } label: { Image(systemName: "forward.end.fill").font(.title) }
                        }
                        .foregroundStyle(.white)

                        if music.canShuffle {
                            HStack(spacing: 40) {
                                Button { music.toggleShuffle() } label: { Image(systemName: "shuffle") }
                                    .foregroundStyle(music.shuffle ? Theme.accent : .secondary)
                                Button { music.toggleRepeat() } label: { Image(systemName: "repeat") }
                                    .foregroundStyle(music.repeatOn ? Theme.accent : .secondary)
                            }
                            .font(.title3)
                            .padding(.horizontal, 28).padding(.vertical, 10)
                            .background(Theme.surface, in: Capsule())
                        }
                    }

                    VStack(spacing: 0) {
                        if LyricsService.isAvailable {
                            Toggle(isOn: $music.showLyrics) { Label("Lyrics on the dash", systemImage: "quote.bubble") }
                                .padding(14)
                            Divider().padding(.leading, 14)
                        }
                        HStack {
                            Label("Source", systemImage: "music.quarternote.3")
                            Spacer()
                            Text(music.source.rawValue).foregroundStyle(.secondary)
                        }
                        .padding(14)
                        if !music.spotifyLinked || music.access != .authorized {
                            Divider().padding(.leading, 14)
                            HStack(spacing: 10) {
                                if !music.spotifyLinked {
                                    Button { music.spotify.link() } label: { Label("Link Spotify", systemImage: "link") }
                                        .buttonStyle(.bordered).tint(Color(red: 0.12, green: 0.84, blue: 0.38))
                                }
                                if music.access != .authorized {
                                    Button("Allow Apple Music") { music.requestAccess() }.buttonStyle(.bordered)
                                }
                                Spacer()
                            }
                            .padding(14)
                        } else if !music.spotifyConnected {
                            Divider().padding(.leading, 14)
                            Text("Spotify linked — open Spotify to connect").font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }
                    }
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
                }
                .padding(20)
            }
            .background(
                ZStack {
                    Theme.background
                    if let art = music.artworkImage {
                        Image(uiImage: art).resizable().scaledToFill().blur(radius: 60).opacity(0.35)
                    }
                }
                .ignoresSafeArea()
            )
            .navigationTitle("Media")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private static func time(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Status

struct StatusView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var music: MusicService
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        List {
            Section("Dash") {
                row("Connection", value: linkText)
                row("Auto-connect", value: model.autoConnect ? "On" : "Off")
                row("Bike IP", value: model.manualHost.isEmpty ? "Automatic" : model.manualHost)
                row("Layout", value: model.layout.preset.label)
            }
            Section("Phone") {
                TimelineView(.periodic(from: .now, by: 10)) { _ in
                    VStack(spacing: 0) {
                        row("Battery", value: BridgeModel.battery())
                        row("Temperature", value: BridgeModel.thermal())
                    }
                }
            }
            Section("Now") {
                row("Navigation", value: nav.destination?.name ?? "—")
                row("Music source", value: music.source.rawValue)
                row("Lyrics", value: music.showLyrics ? (music.hasLyrics ? "On" : "On (none for this song)") : "Off")
            }
            Section {
                NavigationLink { LogsView(model: model) } label: { Label("Logs", systemImage: "doc.text.magnifyingglass") }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Status")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var linkText: String {
        switch model.link {
        case .off: return model.stopped ? "Stopped" : "Off"
        case .searching: return "Searching"
        case .connected: return "Connected"
        }
    }

    private func row(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
