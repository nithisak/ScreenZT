// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import MapKit

struct NavigationPanel: View {
    @ObservedObject var nav: NavigationEngine
    var onNavigate: (MKMapItem) -> Void
    var onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("4 · Navigation", systemImage: "location.north.line").font(.headline)
            if let destination = nav.destination {
                Text(destination.name ?? "Destination").font(.subheadline.bold())
                if !nav.summary.isEmpty {
                    Text(nav.summary).font(.caption).foregroundStyle(.secondary)
                }
                Button("Stop navigation", role: .destructive, action: onStop)
                    .buttonStyle(.bordered)
            } else {
                HStack {
                    TextField("Search destination", text: $nav.query)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.search)
                        .onSubmit { nav.search() }
                    Button("Search") { nav.search() }
                        .buttonStyle(.bordered)
                }
                ForEach(nav.results, id: \.self) { item in
                    Button { onNavigate(item) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Unnamed place").font(.subheadline)
                            Text(item.placemark.title ?? "").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !nav.summary.isEmpty {
                    Text(nav.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct MusicPanel: View {
    @ObservedObject var music: MusicService

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("5 · Music", systemImage: "music.note").font(.headline)
            if music.access != .authorized {
                Button("Allow Apple Music access") { music.requestAccess() }
                    .buttonStyle(.borderedProminent)
                Text("Shows Apple Music on the dash. Spotify and other apps don't share what's playing with other iOS apps.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(music.title.isEmpty ? "Nothing playing in Apple Music" : music.title)
                    .font(.subheadline.bold())
                if !music.artist.isEmpty {
                    Text(music.artist).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 32) {
                    Button { music.previous() } label: { Image(systemName: "backward.fill") }
                    Button { music.playPause() } label: {
                        Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                    }
                    Button { music.next() } label: { Image(systemName: "forward.fill") }
                }
                .font(.title2)
            }
        }
    }
}

struct FitPanel: View {
    @Binding var layout: DashLayout
    @Binding var showGuide: Bool
    private let step: CGFloat = 0.01

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("6 · Fit picture to dash", systemImage: "arrow.up.left.and.arrow.down.right")
                .font(.headline)
            Toggle("Show yellow frame on the dash", isOn: $showGuide).font(.subheadline)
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
