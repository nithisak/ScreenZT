// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import MapKit

struct NavigationPanel: View {
    @ObservedObject var nav: NavigationEngine
    var onNavigate: (MKMapItem) -> Void
    var onRecent: (RecentPlace) -> Void
    var onStop: () -> Void
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Navigation", systemImage: "location.north.line.fill").font(.headline)
            if let destination = nav.destination {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(destination.name ?? "Destination").font(.title3.bold())
                        if !nav.summary.isEmpty {
                            Text(nav.summary).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("End", role: .destructive, action: onStop).buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Where to?", text: $nav.query)
                        .focused($searching)
                        .submitLabel(.search)
                        .onSubmit { searching = false; nav.search() }
                    if !nav.query.isEmpty {
                        Button { nav.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

                if !nav.results.isEmpty {
                    ForEach(nav.results, id: \.self) { item in
                        placeRow(icon: "mappin.circle.fill", title: item.name ?? "Unnamed place",
                                 subtitle: item.placemark.title ?? "") { searching = false; onNavigate(item) }
                    }
                } else if !nav.recents.isEmpty {
                    Text("Recent").font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(nav.recents, id: \.self) { place in
                        placeRow(icon: "clock.arrow.circlepath", title: place.name, subtitle: place.subtitle) {
                            searching = false
                            onRecent(place)
                        }
                        .contextMenu {
                            Button("Remove", role: .destructive) { nav.removeRecent(place) }
                        }
                    }
                }
                if !nav.summary.isEmpty {
                    Text(nav.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func placeRow(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "arrow.triangle.turn.up.right.circle.fill").foregroundStyle(Theme.good)
            }
            .padding(.vertical, 4)
        }
    }
}

struct MusicPanel: View {
    @ObservedObject var music: MusicService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Music", systemImage: "music.note").font(.headline)
                Spacer()
                if music.source != .none {
                    Text(music.source.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
            HStack(spacing: 14) {
                Group {
                    if let art = music.artworkImage {
                        Image(uiImage: art).resizable().scaledToFill()
                    } else {
                        Image(systemName: "music.note").font(.title2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.06))
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(music.title.isEmpty ? "Nothing playing" : music.title)
                        .font(.subheadline.bold()).lineLimit(1)
                    Text(music.title.isEmpty ? "Play music and it shows on the dash" : music.artist)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if music.showLyrics && !music.title.isEmpty {
                        Label(music.hasLyrics ? "Lyrics on the dash" : "No synced lyrics for this song",
                              systemImage: "quote.bubble")
                            .font(.caption2).foregroundStyle(music.hasLyrics ? Theme.good : .secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if !music.title.isEmpty {
                HStack(spacing: 44) {
                    Button { music.previous() } label: { Image(systemName: "backward.fill") }
                    Button { music.playPause() } label: {
                        Image(systemName: music.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle)
                    }
                    Button { music.next() } label: { Image(systemName: "forward.fill") }
                }
                .font(.title2)
                .frame(maxWidth: .infinity)
            }
            HStack(spacing: 10) {
                if !music.spotifyLinked {
                    Button { music.spotify.link() } label: { Label("Link Spotify", systemImage: "link") }
                        .buttonStyle(.bordered)
                        .tint(Color(red: 0.12, green: 0.84, blue: 0.38))
                } else if !music.spotifyConnected {
                    Label("Spotify linked — open Spotify to connect", systemImage: "info.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if music.access != .authorized {
                    Button("Allow Apple Music") { music.requestAccess() }.buttonStyle(.bordered)
                }
            }
            .font(.caption)
        }
    }
}

struct FitPanel: View {
    @Binding var layout: DashLayout
    @Binding var showGuide: Bool
    private let step: CGFloat = 0.01

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Show yellow frame on the dash", isOn: $showGuide)
            HStack(spacing: 10) {
                Button { layout.offsetX -= step } label: { Image(systemName: "arrow.left") }
                VStack(spacing: 10) {
                    Button { layout.offsetY -= step } label: { Image(systemName: "arrow.up") }
                    Button { layout.offsetY += step } label: { Image(systemName: "arrow.down") }
                }
                Button { layout.offsetX += step } label: { Image(systemName: "arrow.right") }
                Spacer()
                Button { layout.scale = max(0.6, layout.scale - step) } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                Button { layout.scale = min(1.2, layout.scale + step) } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
            }
            .font(.title3)
            .buttonStyle(.bordered)
            HStack {
                Text(String(format: "x %+.2f   y %+.2f   size %.2f",
                            Double(layout.offsetX), Double(layout.offsetY), Double(layout.scale)))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { layout = DashLayout() }.font(.caption)
            }
        }
    }
}
