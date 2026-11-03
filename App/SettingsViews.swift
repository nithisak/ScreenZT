// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: BridgeModel
    @State private var scannerOpen = false

    var body: some View {
        Form {
            Section {
                Toggle("Auto-connect", isOn: $model.autoConnect)
                Toggle("Keep iPhone screen on", isOn: $model.keepScreenOn)
                TextField("Bike IP (blank = find automatically)", text: $model.manualHost)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Connection")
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
                    LabeledContent("Bike Wi-Fi", value: pairing.ssid.isEmpty ? "phone hotspot" : pairing.ssid)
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
                Picker("Show", selection: $model.layout.mode) {
                    ForEach(DashViewMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.layout.mode == .split {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Music panel width: \(Int((model.layout.split * 100).rounded()))%").font(.subheadline)
                        Slider(value: $model.layout.split, in: 0.2...0.5, step: 0.01) {
                            Text("Music panel width")
                        } minimumValueLabel: { Image(systemName: "map") } maximumValueLabel: { Image(systemName: "music.note") }
                    }
                    Toggle("Music on the right", isOn: $model.layout.musicOnRight)
                }
            } header: {
                Text("Dash layout")
            } footer: {
                Text("Changes show on the dash right away. Map only adds a small now-playing pill on the map.")
            }

            MusicSettings(music: model.music)

            Section {
                MapModePicker(nav: model.nav)
            } header: {
                Text("Dash map")
            } footer: {
                Text("3D tilts the camera forward like a car navigator. When parked, the map faces along the route.")
            }

            Section {
                FitPanel(layout: $model.layout, showGuide: $model.showFitGuide)
            } header: {
                Text("Fit picture to dash")
            } footer: {
                Text("Turn on the yellow frame, then move and resize until the dashed line sits just above the dash's rpm/fuel bar.")
            }

            Section("About") {
                LabeledContent("Version", value: Self.version)
                Text("Logs: Files app → On My iPhone → ScreenZT → Logs").font(.caption)
                Text("Open source (AGPL-3.0). Not affiliated with Zontes, CFMoto, Carbit or Apple.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $scannerOpen) {
            QRScannerView(onCode: { code in
                model.qrInput = code
                model.parseQRCode()
                scannerOpen = false
            }, onClose: { scannerOpen = false })
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }
}

private struct MusicSettings: View {
    @ObservedObject var music: MusicService

    var body: some View {
        Section {
            Toggle("Show lyrics on the dash", isOn: $music.showLyrics)
            if music.spotifyLinked {
                LabeledContent("Spotify", value: music.spotifyConnected ? "Connected" : "Linked — open Spotify")
                Button("Re-link Spotify") { music.spotify.link() }
                Button("Unlink Spotify", role: .destructive) { music.spotify.unlink() }
            } else {
                Button { music.spotify.link() } label: { Label("Link Spotify", systemImage: "link") }
            }
        } header: {
            Text("Music")
        } footer: {
            Text("Shows Spotify (once linked) or Apple Music. YouTube and other apps don't share what's playing on iOS. Lyrics come from lrclib.net and aren't available for every song — glance, don't read, while riding.")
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
