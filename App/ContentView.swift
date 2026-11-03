// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import MapKit
import PXCWire

final class BridgeModel: ObservableObject {
    enum Link { case off, searching, connected }

    @Published var qrInput = ""
    @Published var manualHost = UserDefaults.standard.string(forKey: "manualHost") ?? "" {
        didSet { UserDefaults.standard.set(manualHost, forKey: "manualHost") }
    }
    @Published var autoConnect = UserDefaults.standard.bool(forKey: "autoConnect") {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "autoConnect"); updateKeeper() }
    }
    /// Off by default: a lit iPhone screen is the biggest source of heat and battery drain.
    @Published var keepScreenOn = UserDefaults.standard.bool(forKey: "keepScreenOn") {
        didSet { UserDefaults.standard.set(keepScreenOn, forKey: "keepScreenOn"); updateIdleTimer() }
    }
    @Published var layout = DashLayout.load() {
        didSet {
            layout.save()
            let value = layout
            dash.update { $0.layout = value }
            nav.invalidateMap()
        }
    }
    @Published var showFitGuide = false {
        didSet { let value = showFitGuide; dash.update { $0.showFitGuide = value } }
    }
    @Published var pairing: BikePairing?
    @Published var logLines: [String] = []
    @Published var pairingStatus = ""
    @Published var wifiStatus = ""
    @Published private(set) var isRunning = false
    @Published private(set) var linked = false
    /// Set by "Stop everything": auto-connect and background location stay off until Connect.
    @Published private(set) var stopped = false
    var link: Link { !isRunning ? .off : linked ? .connected : .searching }
    /// Anything that keeps the app busy (and awake in the background).
    var isActive: Bool { isRunning || nav.isNavigating || (autoConnect && !stopped) }

    let dash: DashState
    let nav: NavigationEngine
    let music: MusicService
    private let bridge = CarbitBridge()
    private let keeper = BackgroundKeeper()
    private var statusTimer: Timer?

    init() {
        let state = DashState()
        dash = state
        nav = NavigationEngine(state: state)
        music = MusicService(state: state)
        bridge.dashState = state
        bridge.event = { [weak self] text in
            DispatchQueue.main.async { [weak self] in self?.note(text, "dash") }
        }
        bridge.onLink = { [weak self] up in
            DispatchQueue.main.async { [weak self] in
                self?.linked = up
                self?.note(up ? "Dash connected" : "Dash disconnected", "dash")
            }
        }
        keeper.onLog = { [weak self] text in
            DispatchQueue.main.async { [weak self] in self?.note(text, "location") }
        }
        keeper.onLocation = { [weak self] location in self?.nav.update(location) }
        nav.onLog = { [weak self] text in self?.note(text, "nav") }
        music.onLog = { [weak self] text in self?.note(text, "music") }

        let info = Bundle.main.infoDictionary
        note("ScreenZT \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")) · "
             + "iOS \(UIDevice.current.systemVersion) · \(Self.deviceModel())", "app")
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.note("Thermal state: \(Self.thermal())", "system")
        }
        // Battery and heat every minute while connected, to correlate with riding.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.note("Battery \(Self.battery()) · thermal \(Self.thermal())", "system")
        }
        if autoConnect {
            DispatchQueue.main.async { [weak self] in self?.connect() }
        }
    }

    /// Location keeps the app alive in the background, so run it only while something needs it.
    private func updateKeeper() {
        if isRunning || nav.isNavigating || (autoConnect && !stopped) { keeper.start() } else { keeper.stop() }
        keeper.setPrecise(nav.isNavigating)
    }

    /// Ends the dash link, navigation, GPS and music polling so iOS can suspend the app.
    func stopEverything() {
        stopped = true
        disconnect()
        nav.stop()
        music.suspend()
        updateKeeper()
        note("Stopped everything — app can sleep in the background", "app")
    }
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isRunning && keepScreenOn
    }

    func navigate(to item: MKMapItem) { nav.navigate(to: item); updateKeeper() }
    func navigate(to recent: RecentPlace) { nav.navigate(to: recent); updateKeeper() }
    func stopNavigation() { nav.stop(); updateKeeper() }

    func note(_ text: String, _ category: String = "app") {
        logLines.append(AppLog.shared.write(category, text))
        if logLines.count > 500 { logLines.removeFirst(logLines.count - 500) }
    }

    func parseQRCode() {
        guard let data = BikePairing.parse(qrInput) else {
            pairingStatus = "QR not recognized (needs an EasyConn/Carbit pairing QR)"
            return
        }
        pairing = data
        pairingStatus = "QR read · model \(data.modelID ?? "unknown")"
        note("Pairing QR read (model \(data.modelID ?? "?"), action \(data.action))", "pairing")
    }

    func joinWiFi() {
        guard let pairing else { wifiStatus = "Scan or paste the QR first"; return }
        guard !pairing.requiresPhoneHotspot else {
            wifiStatus = "This QR asks the bike to join a phone hotspot — not supported yet"
            return
        }
        guard !pairing.isWiFiDirect || pairing.isAPMode else {
            wifiStatus = "Wi-Fi Direct-only QR is not supported on iPhone"
            return
        }
        wifiStatus = "Waiting for iOS permission…"
        BikeWiFi.join(ssid: pairing.ssid, password: pairing.password) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success: self?.wifiStatus = "Joined — iOS will reconnect to it automatically"
                // Sideloaded builds (free Apple ID) lack the Hotspot Configuration entitlement.
                case .failure(let e):
                    self?.note("Wi-Fi auto-join unavailable: \(e.localizedDescription)", "pairing")
                    self?.joinManually(pairing)
                }
            }
        }
    }

    /// Free-Apple-ID builds can't join Wi-Fi programmatically: copy the password and open
    /// Settings so the rider only has to tap the network and paste. Needed once; iOS remembers it.
    private func joinManually(_ pairing: BikePairing) {
        if !pairing.password.isEmpty { UIPasteboard.general.string = pairing.password }
        wifiStatus = "Password copied. In Wi-Fi, tap \"\(pairing.ssid)\", paste, then come back — "
            + "only needed once."
        // Private deep link to the Wi-Fi page; falls back to the Settings app if iOS rejects it.
        let wifi = URL(string: "App-Prefs:WIFI")!
        UIApplication.shared.open(wifi) { opened in
            if !opened, let settings = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(settings)
            }
        }
    }

    func connect() {
        guard !isRunning else { return }
        if stopped { stopped = false; music.resume() }
        isRunning = true
        updateKeeper()
        updateIdleTimer()
        note("Connect requested", "app")
        bridge.start(manualBikeIP: manualHost)
    }
    func disconnect() {
        guard isRunning else { return }
        isRunning = false
        bridge.stop()
        updateKeeper()
        updateIdleTimer()
        note("Disconnect requested", "app")
    }

    private static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "HOT"
        case .critical: return "CRITICAL"
        @unknown default: return "unknown"
        }
    }
    private static func battery() -> String {
        let level = UIDevice.current.batteryLevel
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        return level < 0 ? "?" : "\(Int(level * 100))%\(charging ? " charging" : "")"
    }
    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

struct ContentView: View {
    @StateObject private var model = BridgeModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    StatusCard(model: model, nav: model.nav)
                    QuickToggles(model: model, nav: model.nav, music: model.music)
                    NavigationPanel(nav: model.nav,
                                    onNavigate: { model.navigate(to: $0) },
                                    onStop: { model.stopNavigation() })
                        .panel()
                    MusicPanel(music: model.music).panel()
                    Text("Ride parked when changing settings. ScreenZT does not modify the motorcycle and is not a certified navigation or safety system.")
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("ScreenZT")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { LogsView(model: model) } label: { Image(systemName: "doc.text.magnifyingglass") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView(model: model) } label: { Image(systemName: "gearshape") }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onChange(of: scenePhase) { _, phase in
            model.note("App phase: \(phase)", "app")
            if phase == .active, !model.stopped { model.music.spotify.connectIfPossible() }
        }
        .onOpenURL { url in model.music.spotify.handle(url) }
    }
}

enum Theme {
    static let background = Color(red: 0.04, green: 0.06, blue: 0.09)
    static let panel = Color(red: 0.09, green: 0.12, blue: 0.17)
    static let accent = Color(red: 0.20, green: 0.75, blue: 1.00)
    static let good = Color(red: 0.30, green: 0.85, blue: 0.45)
}

struct StatusCard: View {
    @ObservedObject var model: BridgeModel
    /// Observed so "Stop everything" appears while navigating even when not connected.
    @ObservedObject var nav: NavigationEngine

    var body: some View {
        let (icon, color, title, detail): (String, Color, String, String) = {
            switch model.link {
            case .off:
                return (model.stopped ? "power.circle" : "bolt.horizontal.circle", .secondary,
                        model.stopped ? "Everything stopped" : "Not connected",
                        model.stopped ? "GPS and music are off — tap Connect to start again"
                            : model.autoConnect ? "Auto-connect is on" : "Tap Connect when the bike is on")
            case .searching:
                return ("antenna.radiowaves.left.and.right", Theme.accent, "Looking for the bike…",
                        "Bike on, pairing screen open, iPhone on the bike's Wi-Fi")
            case .connected:
                return ("checkmark.circle.fill", Theme.good, "Connected to dash",
                        "You can lock the iPhone — the dash keeps updating")
            }
        }()
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(color.opacity(0.18)).frame(width: 56, height: 56)
                    Image(systemName: icon)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(color)
                        .symbolEffect(.pulse, isActive: model.link == .searching)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.bold())
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Button {
                if model.isRunning { model.disconnect() } else { model.connect() }
            } label: {
                Label(model.isRunning ? "Disconnect" : "Connect to dash",
                      systemImage: model.isRunning ? "stop.fill" : "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isRunning ? Color.red.opacity(0.8) : Theme.accent)

            if model.isActive {
                Button(role: .destructive) { model.stopEverything() } label: {
                    Label("Stop everything", systemImage: "power")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [color.opacity(0.22), Theme.panel], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(color.opacity(0.35), lineWidth: 1))
        .animation(.easeInOut, value: model.link)
    }
}

/// One-tap switches for the things riders change most.
struct QuickToggles: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var nav: NavigationEngine
    @ObservedObject var music: MusicService

    var body: some View {
        HStack(spacing: 10) {
            chip(model.layout.preset.label, icon: model.layout.preset.icon, on: true) {
                model.layout.preset = model.layout.preset.next
            }
            chip("Lyrics", icon: "quote.bubble.fill", on: music.showLyrics) { music.showLyrics.toggle() }
            chip(nav.mapMode == .tilted3D ? "3D map" : "2D map", icon: "map.fill", on: nav.mapMode == .tilted3D) {
                nav.mapMode = nav.mapMode == .tilted3D ? .headingUp : .tilted3D
            }
            chip("Auto", icon: "arrow.triangle.2.circlepath", on: model.autoConnect) { model.autoConnect.toggle() }
        }
    }

    private func chip(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.bold())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(on ? Color.black : Color.primary)
            .background(on ? Theme.accent : Theme.panel, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: on)
    }
}

extension View {
    func panel() -> some View {
        self.padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}
