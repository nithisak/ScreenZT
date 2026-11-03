// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SwiftUI
import MapKit

/// Mute / unmute spoken directions without leaving the Navigation tab.
private struct VoiceButton: View {
    @ObservedObject var voice: VoiceGuide

    var body: some View {
        Button { voice.enabled.toggle() } label: {
            Image(systemName: voice.enabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .frame(width: 22)
        }
        .buttonStyle(.bordered)
        .tint(voice.enabled ? Theme.accent : .secondary)
        .accessibilityLabel(voice.enabled ? String(localized: "Mute directions") : String(localized: "Unmute directions"))
    }
}

struct NavigationPanel: View {
    @ObservedObject var nav: NavigationEngine
    var onNavigate: (MKMapItem) -> Void
    var onStop: () -> Void
    @StateObject private var search = PlaceSearch()
    @FocusState private var searching: Bool
    @State private var preview: PlaceSheetItem?
    @State private var pickingOnMap = false

    /// Offline-map download state, so the rider knows when it's safe to lock the phone.
    @ViewBuilder private var mapStatus: some View {
        if let d = nav.mapDownload {
            HStack(spacing: 8) {
                ProgressView(value: Double(d.done), total: Double(max(1, d.total)))
                    .tint(Theme.accent)
                    .frame(width: 90)
                Text("Downloading map for locked phone \(d.done)/\(d.total)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        } else if nav.mapReady {
            Label("Map ready — you can lock the phone", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(Theme.good)
                .padding(.top, 4)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Navigation", systemImage: "location.north.line.fill").font(.headline)
            if let destination = nav.destination {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(destination.name ?? "Destination").font(.title3.bold())
                        if !nav.summary.isEmpty {
                            Text(nav.summary).font(.subheadline).foregroundStyle(.secondary)
                        }
                        mapStatus
                    }
                    Spacer()
                    VoiceButton(voice: nav.voice)
                    Button("End", role: .destructive, action: onStop).buttonStyle(.borderedProminent)
                }
            } else {
                searchBar
                categoryChips
                if !search.query.isEmpty {
                    suggestionList
                } else if !search.results.isEmpty {
                    resultList
                } else {
                    savedAndRecent
                }
                if search.busy { ProgressView().frame(maxWidth: .infinity) }
                if !search.message.isEmpty {
                    Text(search.message).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            let engine = nav
            search.location = { [weak engine] in engine?.currentLocation }
        }
        .sheet(item: $preview) { entry in
            PlacePreview(item: entry.item, origin: nav.currentLocation,
                         onNavigate: { item in search.query = ""; search.clearResults(); onNavigate(item) },
                         onSave: { item, kind in nav.save(item, as: kind) })
        }
        .sheet(isPresented: $pickingOnMap) {
            MapPinPicker(start: nav.currentLocation) { item in show(item) }
        }
    }

    // MARK: - Pieces

    private var searchBar: some View {
        HStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Where to?", text: $search.query)
                    .focused($searching)
                    .submitLabel(.search)
                    .onSubmit { searching = false; search.searchAll() }
                if !search.query.isEmpty {
                    Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))

            Button { searching = false; pickingOnMap = true } label: {
                Image(systemName: "mappin.and.ellipse").font(.title3).frame(width: 42, height: 42)
            }
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("Pick on map")

            // PasteButton reads the clipboard without iOS's paste-permission prompt.
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                DispatchQueue.main.async {
                    search.place(fromPasted: text) { item in if let item { show(item) } }
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.roundedRectangle(radius: 12))
            .tint(Color.white.opacity(0.15))
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PlaceSearch.Category.allCases) { category in
                    Button {
                        searching = false
                        search.searchNearby(category)
                    } label: {
                        Label(category.label, systemImage: category.icon)
                            .font(.caption.bold())
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var suggestionList: some View {
        ForEach(Array(search.suggestions.enumerated()), id: \.offset) { _, suggestion in
            placeRow(icon: "mappin.circle.fill", title: suggestion.title, subtitle: suggestion.subtitle, trailing: nil) {
                searching = false
                search.resolve(suggestion) { item in if let item { show(item) } }
            }
        }
    }

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(search.resultsTitle).font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { search.clearResults() }.font(.caption)
            }
            ForEach(search.results, id: \.self) { item in
                placeRow(icon: "mappin.circle.fill", title: item.name ?? String(localized: "Unnamed place"),
                         subtitle: item.placemark.title ?? "", trailing: search.distanceText(item)) { show(item) }
            }
        }
    }

    @ViewBuilder private var savedAndRecent: some View {
        HStack(spacing: 10) {
            savedButton(.home, title: String(localized: "Home"), icon: "house.fill")
            savedButton(.work, title: String(localized: "Work"), icon: "briefcase.fill")
        }
        let stars = nav.saved.filter { $0.kind == .star }
        if !stars.isEmpty {
            Text("Favorites").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(stars, id: \.self) { entry in
                placeRow(icon: "star.fill", title: entry.place.name, subtitle: entry.place.subtitle, trailing: nil) {
                    show(NavigationEngine.item(from: entry.place))
                }
                .contextMenu { Button("Remove", role: .destructive) { nav.removeSaved(entry) } }
            }
        }
        if !nav.recents.isEmpty {
            Text("Recent").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(nav.recents, id: \.self) { place in
                placeRow(icon: "clock.arrow.circlepath", title: place.name, subtitle: place.subtitle, trailing: nil) {
                    show(NavigationEngine.item(from: place))
                }
                .contextMenu { Button("Remove", role: .destructive) { nav.removeRecent(place) } }
            }
        }
    }

    private func savedButton(_ kind: SavedKind, title: String, icon: String) -> some View {
        let entry = nav.savedPlace(kind)
        return Button {
            if let entry { show(NavigationEngine.item(from: entry.place)) }
            else { search.message = String(localized: "Open any place and choose Save place → Set as \(title)") }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title3).foregroundStyle(entry == nil ? Color.secondary : Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.bold())
                    Text(entry?.place.name ?? String(localized: "Not set")).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let entry { Button("Remove \(title)", role: .destructive) { nav.removeSaved(entry) } }
        }
    }

    private func show(_ item: MKMapItem) {
        searching = false
        // Let a closing sheet (map picker) finish dismissing before presenting the preview.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { preview = PlaceSheetItem(item: item) }
    }

    private func placeRow(icon: String, title: String, subtitle: String, trailing: String?,
                          action: @escaping () -> Void) -> some View {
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
                if let trailing { Text(trailing).font(.caption.bold()).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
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
                    Text(music.title.isEmpty ? String(localized: "Nothing playing") : music.title)
                        .font(.subheadline.bold()).lineLimit(1)
                    Text(music.title.isEmpty ? String(localized: "Play music and it shows on the dash") : music.artist)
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
