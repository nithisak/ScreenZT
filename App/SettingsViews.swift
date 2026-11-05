// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SwiftUI
import AVFoundation

struct SettingsView: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        List {
            Section {
                link("Bike connection", "Pairing, Wi-Fi, auto-connect", icon: "link", color: Theme.accent) {
                    ConnectionSettingsPage(model: model)
                }
                link("Dash screen", "Layout, preview, fit to the dash", icon: "rectangle.on.rectangle", color: .blue) {
                    DashSettingsPage(model: model)
                }
                link("Navigation", "Voice, 2D / 3D map, motorways", icon: "location.north.line.fill", color: Theme.good) {
                    NavigationSettingsPage(model: model)
                }
                link("Music", "Spotify, Apple Music, lyrics", icon: "music.note", color: .pink) {
                    MusicSettingsPage(music: model.music)
                }
            }
            #if !APPSTORE
            Section {
                link("Testing without riding", "Simulated ride, locked-phone map", icon: "testtube.2", color: .orange) {
                    TestingSettingsPage(model: model)
                }
            }
            #endif
            Section {
                link("Status & logs", "Bike, phone and connection info", icon: "chart.bar.fill", color: .gray) {
                    StatusView(model: model, music: model.music, nav: model.nav)
                }
                link("About", "Version, acknowledgments", icon: "info.circle.fill", color: .gray) {
                    AboutPage()
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func link<D: View>(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, icon: String, color: Color,
                               @ViewBuilder destination: @escaping () -> D) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.body.bold())
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(color.opacity(0.85), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Shared look for the settings sub-pages.
private struct SettingsPage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ConnectionSettingsPage: View {
    @ObservedObject var model: BridgeModel
    @State private var scannerOpen = false

    var body: some View {
        SettingsPage(title: "Bike connection") {
            Section {
                Toggle("Auto-connect", isOn: $model.autoConnect)
                Toggle("Keep iPhone screen on", isOn: $model.keepScreenOn)
            } footer: {
                Text("Auto-connect starts on launch and keeps retrying, so the dash comes back when you switch the bike on. Leaving the screen off saves battery and keeps the phone cooler.")
            }

            Section {
                Button { scannerOpen = true } label: { Label("Scan bike QR", systemImage: "qrcode.viewfinder") }
                TextField("…or paste the QR link", text: $model.qrInput, axis: .vertical)
                    .lineLimit(1...3)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { model.parseQRCode() }
                if !model.qrInput.isEmpty {
                    Button("Read pasted QR") { model.parseQRCode() }
                }
                if !model.pairingStatus.isEmpty {
                    Text(model.pairingStatus).font(.caption).foregroundStyle(.secondary)
                }
                if let pairing = model.pairing {
                    LabeledContent("Bike Wi-Fi") {
                        Text(verbatim: pairing.ssid.isEmpty ? String(localized: "phone hotspot") : pairing.ssid)
                    }
                    Button { model.joinWiFi() } label: {
                        Label("Connect to bike Wi-Fi", systemImage: "wifi")
                    }
                    if !pairing.password.isEmpty {
                        Button { UIPasteboard.general.string = pairing.password } label: {
                            Label("Copy Wi-Fi password", systemImage: "doc.on.doc")
                        }
                    }
                    if !model.wifiStatus.isEmpty {
                        Text(model.wifiStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Pairing (first time only)")
            } footer: {
                Text("With a free Apple ID iOS won't let apps join Wi-Fi themselves, so the button copies the password and opens Wi-Fi settings. Join once — iOS remembers the bike and reconnects on its own.")
            }

            Section {
                TextField("Bike IP (blank = find automatically)", text: $model.manualHost)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Advanced")
            } footer: {
                Text("Only needed if the bike isn't found automatically.")
            }
        }
        .sheet(isPresented: $scannerOpen) {
            QRScannerView(onCode: { code in
                model.qrInput = code
                model.parseQRCode()
                scannerOpen = false
            }, onClose: { scannerOpen = false })
        }
    }
}

private struct DashSettingsPage: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        SettingsPage(title: "Dash screen") {
            Section {
                LayoutPresetGrid(selection: $model.layout.preset)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                NavigationLink { DashPreviewView(model: model) } label: {
                    Label("Preview dash on this phone", systemImage: "rectangle.on.rectangle")
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("Changes show on the dash right away. Eco is the lightest on the phone's battery.")
            }

            Section {
                FitPanel(layout: $model.layout, showGuide: $model.showFitGuide)
            } header: {
                Text("Fit picture to dash")
            } footer: {
                Text("Turn on the yellow frame, then move and resize until the dashed line sits just above the dash's rpm/fuel bar.")
            }
        }
    }
}

private struct NavigationSettingsPage: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        SettingsPage(title: "Navigation") {
            VoiceSettings(voice: model.nav.voice)

            Section {
                MapModePicker(nav: model.nav)
                RoadRulesToggle(nav: model.nav)
            } header: {
                Text("Map and route")
            } footer: {
                Text("2D glides smoothly with every movement. 3D tilts the camera forward like a car navigator but updates in steps, and turns 2D while the phone is locked. Motorcycles under 400 cc may not use motorways or expressways in Thailand. TomTom plans routes for motorcycles and states every turn exactly; off, or without signal, Apple Maps routes are used.")
            }
        }
    }
}

private struct MusicSettingsPage: View {
    let music: MusicService

    var body: some View {
        SettingsPage(title: "Music") { MusicSettings(music: music) }
    }
}

#if !APPSTORE
private struct TestingSettingsPage: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        SettingsPage(title: "Testing without riding") {
            Section {
                TestingSettings(nav: model.nav)
                NavigationLink { DashPreviewView(model: model) } label: {
                    Label("Preview dash on this phone", systemImage: "rectangle.on.rectangle")
                }
            } footer: {
                Text("Pick a destination, then turn on the simulated ride: the app drives the route at the chosen speed with fake GPS. \"Map like locked phone\" draws the dash map from the cached tiles with the screen on, so you can see it in the preview.")
            }
        }
    }
}
#endif

private struct AboutPage: View {
    var body: some View {
        SettingsPage(title: "About") {
            Section {
                LabeledContent("Version") { Text(verbatim: Self.version) }
                Text("Logs: Files app → On My iPhone → ScreenZT → Logs").font(.caption)
                NavigationLink { AcknowledgmentsView() } label: { Text("Acknowledgments") }
                Text("© 2026 nithisak. Not affiliated with Zontes, CFMoto, Carbit, Apple or Spotify.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }
}

private struct VoiceSettings: View {
    @ObservedObject var voice: VoiceGuide

    var body: some View {
        Section {
            Toggle(isOn: $voice.enabled) { Label("Spoken directions", systemImage: "speaker.wave.2.fill") }
            if voice.enabled {
                Toggle("Lower music while speaking", isOn: $voice.duckMusic)
                HStack {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $voice.volume, in: 0.3...1)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                Picker("Voice", selection: $voice.voiceID) {
                    Text("Best available").tag("")
                    ForEach(VoiceGuide.voices, id: \.identifier) { v in
                        Text("\(v.name)\(Self.quality(v))").tag(v.identifier)
                    }
                }
                Button { voice.test() } label: { Label("Test voice", systemImage: "play.circle") }
            }
        } header: {
            Text("Voice guidance")
        } footer: {
            Text("Plays through the phone or a Bluetooth helmet intercom, also with the phone locked. Better voices: iPhone Settings → Accessibility → Spoken Content → Voices → Thai.")
        }
    }

    private static func quality(_ v: AVSpeechSynthesisVoice) -> String {
        switch v.quality {
        case .premium: return String(localized: " (premium)")
        case .enhanced: return String(localized: " (enhanced)")
        default: return ""
        }
    }
}

private struct RoadRulesToggle: View {
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        if TomTomRouting.isAvailable {
            Toggle(isOn: $nav.useTomTom) { Label("Motorcycle routes (TomTom)", systemImage: "scooter") }
        }
        Toggle(isOn: $nav.avoidMotorways) { Label("Avoid motorways and tolls", systemImage: "road.lanes") }
    }
}

private struct TestingSettings: View {
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        Toggle(isOn: $nav.simulating) { Label("Simulated ride", systemImage: "figure.outdoor.cycle") }
            .disabled(!nav.isNavigating && !nav.simulating)
        Picker("Speed", selection: $nav.simSpeedKmh) {
            ForEach([20.0, 40.0, 80.0], id: \.self) { kmh in Text("\(Int(kmh)) km/h").tag(kmh) }
        }
        .pickerStyle(.segmented)
        Toggle(isOn: $nav.forceOffline) { Label("Map like locked phone", systemImage: "lock.fill") }
    }
}

/// The dash picture rendered live on the phone — handy without the bike, and as the demo for
/// App Review. Uses the same renderer and state as the stream.
struct DashPreviewView: View {
    @ObservedObject var model: BridgeModel

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    if let image = DashRenderer.previewImage(model.dash.snapshot) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1)))
                    }
                }
                LayoutPresetGrid(selection: $model.layout.preset)
                Text("This is exactly what the dash shows. The bottom strip is covered by the dash's own rpm/fuel bar. Start navigation or play music to see them here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Dash preview")
        .onAppear { model.dash.update { $0.previewing = true }; model.nav.invalidateMap() }
        .onDisappear { model.dash.update { $0.previewing = false } }
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Credits and third-party licence notices (BigInt's MIT licence must ship with the app).
struct AcknowledgmentsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section("Protocol research",
                        "ScreenZT is an original implementation. The EasyConn/Carbit protocol details it works with were first documented by the open-source OpenCfMoto (zanderp) and RideScreen AA (mgb1982) projects. Thank you.")
                section("BigInt — MIT License",
                        """
                        Copyright (c) 2016-2017 Károly Lőrentey

                        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

                        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

                        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
                        """)
                section("Spotify iOS SDK", "Used under the Spotify Developer Terms.")
                section("Maps", "Apple Maps (MapKit).")
            }
            .padding(16)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Acknowledgments")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(body).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Layout presets as tappable thumbnails of the dash.
struct LayoutPresetGrid: View {
    @Binding var selection: DashPreset

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(DashPreset.available) { preset in
                Button { selection = preset } label: {
                    VStack(spacing: 6) {
                        LayoutThumbnail(preset: preset)
                            .frame(height: 58)
                        Text(preset.label).font(.caption.bold())
                            .foregroundStyle(selection == preset ? Theme.accent : .primary)
                    }
                    .padding(8)
                    .background(Color.white.opacity(selection == preset ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(selection == preset ? Theme.accent : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A tiny schematic of the dash: blue = map, purple = music, green = turn card.
private struct LayoutThumbnail: View {
    let preset: DashPreset
    private let map = Color(red: 0.25, green: 0.5, blue: 0.85)
    private let music = Color(red: 0.55, green: 0.35, blue: 0.75)
    private let turn = Color(red: 0.15, green: 0.6, blue: 0.4)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, gap: CGFloat = 3
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.black)
                switch preset {
                case .mapOnly:
                    block(map, x: gap, y: gap, w: w - gap * 2, h: h - gap * 2, icon: "map.fill")
                case .musicOnly:
                    block(music, x: gap, y: gap, w: w - gap * 2, h: h - gap * 2, icon: "music.note")
                case .eco:
                    VStack(spacing: 2) {
                        Text("↰ 300 ม.").font(.system(size: 12, weight: .bold))
                        Text("♪ เพลง").font(.system(size: 8)).foregroundStyle(.gray)
                    }
                    .foregroundStyle(.white)
                    .frame(width: w, height: h)
                case .lyrics:
                    Text("ท่อนที่ร้อง ♪")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: w, height: h)
                case .dashboard:
                    let mapW = (w - gap * 3) * 0.54
                    let sideW = w - gap * 3 - mapW
                    let half = (h - gap * 3) / 2
                    block(map, x: gap, y: gap, w: mapW, h: h - gap * 2, icon: "map.fill")
                    block(turn, x: gap * 2 + mapW, y: gap, w: sideW, h: half, icon: "arrow.turn.up.right")
                    block(music, x: gap * 2 + mapW, y: gap * 2 + half, w: sideW, h: half, icon: "music.note")
                default:
                    let sideW = (w - gap * 3) * preset.split
                    let mapW = w - gap * 3 - sideW
                    let sideX = preset.musicOnRight ? gap * 2 + mapW : gap
                    let mapX = preset.musicOnRight ? gap : gap * 2 + sideW
                    block(music, x: sideX, y: gap, w: sideW, h: h - gap * 2, icon: "music.note")
                    block(map, x: mapX, y: gap, w: mapW, h: h - gap * 2, icon: "map.fill")
                }
            }
        }
    }

    private func block(_ color: Color, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, icon: String) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.85))
            .overlay(Image(systemName: icon).font(.system(size: min(w, h) * 0.35)).foregroundStyle(.white))
            .frame(width: w, height: h)
            .offset(x: x, y: y)
    }
}

private struct MusicSettings: View {
    @ObservedObject var music: MusicService

    var body: some View {
        Section {
            Toggle(isOn: $music.enabled) { Label("Music on the dash", systemImage: "music.note") }
            if music.enabled, LyricsService.isAvailable {
                Toggle("Show lyrics on the dash", isOn: $music.showLyrics)
            }
            // Spotify linking needs the music service running.
            if music.enabled, music.spotifyLinked {
                LabeledContent("Spotify", value: music.spotifyConnected ? String(localized: "Connected") : String(localized: "Linked — open Spotify"))
                Button("Re-link Spotify") { music.spotify.link() }
                Button("Unlink Spotify", role: .destructive) { music.spotify.unlink() }
            } else if music.enabled {
                Button { music.spotify.link() } label: { Label("Link Spotify", systemImage: "link") }
            }
        } header: {
            Text("Music")
        } footer: {
            Text("Turn music off for rides without it: no Spotify link, no lyrics downloads, nothing on the dash. Shows Spotify (once linked) or Apple Music. YouTube and other apps don't share what's playing on iOS. Lyrics come from lrclib.net and aren't available for every song — glance, don't read, while riding.")
        }
    }
}

/// Observes the navigation engine directly so the selection updates when changed.
private struct MapModePicker: View {
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        Picker("Map view", selection: $nav.mapMode) {
            ForEach(NavigationEngine.MapMode.allCases) { Text($0.label).tag($0) }
        }
    }
}

struct LogsView: View {
    @ObservedObject var model: BridgeModel
    @State private var confirmClear = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(model.logLines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Self.color(for: line))
                            .textSelection(.enabled)
                            .id(index)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { proxy.scrollTo(model.logLines.count - 1, anchor: .bottom) }
            .onChange(of: model.logLines.count) { _, count in proxy.scrollTo(count - 1, anchor: .bottom) }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { UIPasteboard.general.string = model.logLines.joined(separator: "\n") } label: {
                    Image(systemName: "doc.on.doc")
                }
                ShareLink(items: AppLog.shared.files) { Image(systemName: "square.and.arrow.up") }
                Button(role: .destructive) { confirmClear = true } label: { Image(systemName: "trash") }
            }
        }
        .confirmationDialog("Delete all saved log files?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete logs", role: .destructive) {
                AppLog.shared.clear()
                model.logLines.removeAll()
            }
        }
    }

    private static func color(for line: String) -> Color {
        let l = line.lowercased()
        if l.contains("fail") || l.contains("error") || l.contains("denied") || l.contains("hot") { return .orange }
        if l.contains("connected") || l.contains("accepted") || l.contains("works") || l.contains("restored") { return Theme.good }
        return .primary.opacity(0.85)
    }
}
