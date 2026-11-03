// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import MapKit
import PXCWire

final class BridgeModel: ObservableObject {
    @Published var qrInput = ""
    @Published var manualHost = UserDefaults.standard.string(forKey: "manualHost") ?? "" {
        didSet { UserDefaults.standard.set(manualHost, forKey: "manualHost") }
    }
    @Published var autoConnect = UserDefaults.standard.bool(forKey: "autoConnect") {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "autoConnect"); updateKeeper() }
    }
    @Published var layout = DashLayout.load() {
        didSet { layout.save(); let value = layout; dash.update { $0.layout = value } }
    }
    @Published var showFitGuide = false {
        didSet { let value = showFitGuide; dash.update { $0.showFitGuide = value } }
    }
    @Published var pairing: BikePairing?
    @Published var logLines: [String] = []
    @Published var status = "Not connected"
    @Published var wifiStatus = "Not joined"
    @Published private(set) var isRunning = false
    let dash: DashState
    let nav: NavigationEngine
    let music: MusicService
    private let bridge = CarbitBridge()
    private let keeper = BackgroundKeeper()

    init() {
        let state = DashState()
        dash = state
        nav = NavigationEngine(state: state)
        music = MusicService(state: state)
        bridge.dashState = state
        bridge.event = { [weak self] text in
            DispatchQueue.main.async { [weak self] in self?.note(text) }
        }
        keeper.onLog = { [weak self] text in
            DispatchQueue.main.async { [weak self] in self?.note(text) }
        }
        keeper.onLocation = { [weak self] location in self?.nav.update(location) }
        nav.onLog = { [weak self] text in self?.note(text) }
        if autoConnect {
            DispatchQueue.main.async { [weak self] in self?.connect() }
        }
    }

    /// Location keeps the app alive in the background, so run it only while something needs it.
    private func updateKeeper() {
        if isRunning || autoConnect || nav.isNavigating { keeper.start() } else { keeper.stop() }
    }

    func navigate(to item: MKMapItem) { nav.navigate(to: item); updateKeeper() }
    func stopNavigation() { nav.stop(); updateKeeper() }

    func note(_ text: String) {
        let clock = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        logLines.append("[\(clock)] \(text)")
        if logLines.count > 250 { logLines.removeFirst() }
        status = text
    }

    func parseQRCode() {
        guard let data = BikePairing.parse(qrInput) else {
            status = "QR not recognized (requires Carbit SSID/PWD QR)"
            return
        }
        pairing = data
        status = "QR parsed · modelId: \(data.modelID ?? "unknown")"
    }

    func joinWiFi() {
        guard let pairing else { status = "Scan or paste QR first"; return }
        guard !pairing.requiresPhoneHotspot else {
            wifiStatus = "Phone-hotspot mode is not implemented in this PoC"
            return
        }
        guard !pairing.isWiFiDirect || pairing.isAPMode else {
            wifiStatus = "Wi-Fi Direct-only QR is not supported by iOS Hotspot Configuration"
            return
        }
        wifiStatus = "Waiting for iOS permission…"
        BikeWiFi.join(ssid: pairing.ssid, password: pairing.password) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success: self?.wifiStatus = "Join request accepted — verify Wi-Fi in Settings"
                // Sideloaded builds (free Apple ID) lack the Hotspot Configuration entitlement.
                case .failure(let e): self?.wifiStatus = "Auto-join unavailable (\(e.localizedDescription)). " +
                    "Open Settings → Wi-Fi and join \"\(pairing.ssid)\" manually, then return here."
                }
            }
        }
    }
    func connect() {
        isRunning = true
        updateKeeper()
        UIApplication.shared.isIdleTimerDisabled = true
        bridge.start(manualBikeIP: manualHost)
    }
    func disconnect() {
        isRunning = false
        bridge.stop()
        updateKeeper()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

struct ContentView: View {
    @StateObject private var model = BridgeModel()
    @State private var scannerOpen = false
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    VStack(alignment: .leading, spacing: 9) {
                        Label("1 · Pairing QR", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                        HStack {
                            Button("Scan QR") { scannerOpen = true }
                                .buttonStyle(.borderedProminent)
                            Button("Parse pasted QR") { model.parseQRCode() }
                                .buttonStyle(.bordered)
                        }
                        TextField("Paste EasyConn QR URL", text: $model.qrInput, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(2...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if let pairing = model.pairing {
                            Text("SSID: \(pairing.ssid.isEmpty ? "phone hotspot" : pairing.ssid) · modelId: \(pairing.modelID ?? "?")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Mode: \(pairing.requiresPhoneHotspot ? "phone hotspot" : pairing.isWiFiDirect ? "Wi-Fi Direct / AP" : "AP")")
                                .font(.caption)
                        }
                    }
                    .panel()

                    VStack(alignment: .leading, spacing: 9) {
                        Label("2 · Join motorcycle Wi-Fi", systemImage: "wifi").font(.headline)
                        HStack {
                            Button("Join bike Wi-Fi") { model.joinWiFi() }
                                .buttonStyle(.borderedProminent)
                            if let pairing = model.pairing, !pairing.password.isEmpty {
                                Button("Copy Wi-Fi password") { UIPasteboard.general.string = pairing.password }
                                    .buttonStyle(.bordered)
                            }
                        }
                        Text(model.wifiStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    .panel()

                    VStack(alignment: .leading, spacing: 9) {
                        Label("3 · Connect EasyConn", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.headline)
                        Toggle("Auto-connect (start on launch, keep retrying)", isOn: $model.autoConnect)
                            .font(.subheadline)
                        TextField("Bike IP (optional — leave blank for Bonjour)", text: $model.manualHost)
                            .keyboardType(.numbersAndPunctuation)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        HStack {
                            Button(model.isRunning ? "Running…" : "Connect dash") { model.connect() }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isRunning)
                            Button("Stop", role: .destructive) { model.disconnect() }
                                .buttonStyle(.bordered)
                        }
                        Text("The dash shows the map, next turn, speed and music once connected. Keeps running when the app is in the background or the screen is locked.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .panel()

                    NavigationPanel(nav: model.nav,
                                    onNavigate: { model.navigate(to: $0) },
                                    onStop: { model.stopNavigation() })
                        .panel()
                    MusicPanel(music: model.music).panel()
                    FitPanel(layout: $model.layout, showGuide: $model.showFitGuide).panel()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Live diagnostics", systemImage: "terminal").font(.headline)
                            Spacer()
                            Button("Copy logs") {
                                UIPasteboard.general.string = model.logLines.joined(separator: "\n")
                            }
                            .font(.caption)
                        }
                        Text(model.status).font(.caption).foregroundStyle(.cyan)
                        Text(model.logLines.suffix(22).joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
                            .textSelection(.enabled)
                    }
                    .panel()
                    Text("EXPERIMENTAL · Keep iPhone unlocked, stationary and connected to the bike's Wi-Fi. This does not modify motorcycle firmware and is not a certified navigation/safety system.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .background(Color(red: 0.045, green: 0.07, blue: 0.11))
            .preferredColorScheme(.dark)
            .navigationTitle("RideScreen iOS PoC")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: scenePhase) { _, phase in model.note("App phase: \(phase)") }
            .sheet(isPresented: $scannerOpen) {
                QRScannerView(onCode: { code in
                    model.qrInput = code
                    model.parseQRCode()
                    scannerOpen = false
                }, onClose: { scannerOpen = false })
            }
        }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("ZONTES · EASYCONN")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.cyan)
            Text("RideScreen for iPhone")
                .font(.title2.bold())
            Text("Navigation, music and speed on your Zontes / EasyConn dash.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

extension View {
    func panel() -> some View {
        self.padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.09, green: 0.13, blue: 0.20), in: RoundedRectangle(cornerRadius: 16))
    }
}
