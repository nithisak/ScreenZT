// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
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
    /// The dash has connected at least once; until then Home shows the setup steps.
    @Published private(set) var pairedBefore = UserDefaults.standard.bool(forKey: "pairedBefore")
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
                // Starting a ride: renew an expired Spotify session now (one hop to Spotify and
                // back), but only for riders who listen on Spotify.
                if up, let music = self?.music, music.enabled, music.usesSpotify { music.spotify.refreshIfExpired() }
                if up, self?.pairedBefore == false {
                    self?.pairedBefore = true
                    UserDefaults.standard.set(true, forKey: "pairedBefore")
                }
                self?.note(up ? "Dash connected" : "Dash disconnected", "dash")
            }
        }
        keeper.onLog = { [weak self] text in
            DispatchQueue.main.async { [weak self] in self?.note(text, "location") }
        }
        keeper.onLocation = { [weak self] location in self?.nav.update(location) }
        nav.onLog = { [weak self] text in self?.note(text, "nav") }
        nav.onEnded = { [weak self] in self?.updateKeeper() }
        music.onLog = { [weak self] text in self?.note(text, "music") }

        let info = Bundle.main.infoDictionary
        note("ScreenZT \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?")) · "
             + "iOS \(UIDevice.current.systemVersion) · \(Self.deviceModel())", "app")
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.note("Thermal state: \(Self.thermal())", "system")
            self?.updatePowerSaver()
        }
        NotificationCenter.default.addObserver(forName: UIDevice.batteryLevelDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.updatePowerSaver() }
        NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.updatePowerSaver() }
        // Battery, heat and the app's CPU use every minute while connected, to correlate with riding.
        statusTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.note("Battery \(Self.battery()) · thermal \(Self.thermal()) · CPU \(self.cpuSinceLastCheck())", "system")
        }
        updatePowerSaver()
        // Swiping the app away ends everything, including the location session.
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.keeper.stop()
            self?.note("App closed — location stopped", "app")
        }
        if UIApplication.shared.applicationState == .background {
            // iOS relaunched us in the background (a location session left by the last run):
            // stay off until the rider opens the app.
            note("Launched by iOS in the background — staying off until opened", "app")
            keeper.clear()
            autoConnectPending = autoConnect
        } else if autoConnect {
            DispatchQueue.main.async { [weak self] in self?.connect() }
        } else {
            keeper.clear()
        }
    }

    /// Auto-connect deferred from a background launch.
    private var autoConnectPending = false

    /// The app came to the screen.
    func becameActive() {
        if autoConnectPending, !stopped {
            autoConnectPending = false
            connect()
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
            pairingStatus = String(localized: "QR not recognized (needs an EasyConn/Carbit pairing QR)")
            return
        }
        pairing = data
        pairingStatus = String(localized: "QR read · model \(data.modelID ?? "unknown")")
        note("Pairing QR read (model \(data.modelID ?? "?"), action \(data.action))", "pairing")
    }

    func joinWiFi() {
        guard let pairing else { wifiStatus = String(localized: "Scan or paste the QR first"); return }
        guard !pairing.requiresPhoneHotspot else {
            wifiStatus = String(localized: "This QR asks the bike to join a phone hotspot — not supported yet")
            return
        }
        guard !pairing.isWiFiDirect || pairing.isAPMode else {
            wifiStatus = String(localized: "Wi-Fi Direct-only QR is not supported on iPhone")
            return
        }
        wifiStatus = String(localized: "Waiting for iOS permission…")
        BikeWiFi.join(ssid: pairing.ssid, password: pairing.password) { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success: self?.wifiStatus = String(localized: "Joined — iOS will reconnect to it automatically")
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
        wifiStatus = String(localized: "Password copied. In Wi-Fi, tap \"\(pairing.ssid)\", paste, then come back — only needed once.")
        let settings = URL(string: UIApplication.openSettingsURLString)
        #if APPSTORE
        // App Store builds get the Hotspot entitlement, so this path is rare; avoid private URLs.
        if let settings { UIApplication.shared.open(settings) }
        #else
        // Private deep link to the Wi-Fi page; falls back to the Settings app if iOS rejects it.
        UIApplication.shared.open(URL(string: "App-Prefs:WIFI")!) { opened in
            if !opened, let settings { UIApplication.shared.open(settings) }
        }
        #endif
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

    /// Why power saver is on (shown on Home), or nil when off. Hot phone (serious/critical) or
    /// battery under 20 % while not charging; it turns off again once cool and above 25 %.
    @Published private(set) var powerSaver: String?

    private func updatePowerSaver() {
        let thermal = ProcessInfo.processInfo.thermalState
        let level = UIDevice.current.batteryLevel
        let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        let hot = thermal == .serious || thermal == .critical
        let low = level >= 0 && !charging && level < (powerSaver == nil ? 0.2 : 0.25)
        let reason: String? = hot ? String(localized: "phone is hot") : low ? String(localized: "battery low") : nil
        guard reason != powerSaver else { return }
        powerSaver = reason
        dash.update { $0.powerSaver = reason != nil }
        nav.invalidateMap()
        note(reason.map { "Power saver on (\($0))" } ?? "Power saver off", "system")
    }

    private var lastCPU: (seconds: Double, at: Date)?

    /// The app's CPU time over the last interval as a share of one core ("35%").
    private func cpuSinceLastCheck() -> String {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        defer { lastCPU = (seconds, Date()) }
        guard let last = lastCPU else { return "–" }
        let wall = Date().timeIntervalSince(last.at)
        return wall > 0 ? "\(Int(((seconds - last.seconds) / wall * 100).rounded()))%" : "–"
    }

    static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "HOT"
        case .critical: return "CRITICAL"
        @unknown default: return "unknown"
        }
    }
    static func battery() -> String {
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

enum AppTab: Hashable { case home, navigation, media, settings }

struct ContentView: View {
    @StateObject private var model = BridgeModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = AppTab.home

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { HomeView(model: model, nav: model.nav, music: model.music, tab: $tab) }
                .tabItem { Label(String(localized: "tab.home", defaultValue: "Home"), systemImage: "house.fill") }
                .tag(AppTab.home)
            NavigationTab(model: model, nav: model.nav, music: model.music)
                .tabItem { Label("Navigation", systemImage: "location.north.line.fill") }
                .tag(AppTab.navigation)
            MediaTab(music: model.music)
                .tabItem { Label("Media", systemImage: "music.note") }
                .tag(AppTab.media)
            NavigationStack { SettingsView(model: model) }
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        .toolbarBackground(Theme.surface, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onChange(of: scenePhase) { _, phase in
            model.note("App phase: \(phase)", "app")
            model.dash.update { $0.foreground = phase == .active }
            if phase == .active { model.becameActive() }
            // No Spotify hop just for opening the app; renewal happens when the dash connects.
            if phase == .active, !model.stopped, model.music.enabled {
                model.music.spotify.connectIfPossible()
            }
        }
        .onOpenURL { url in model.music.spotify.handle(url) }
    }
}

/// ScreenZT palette: graphite / surface / cyan / teal / yellow / white.
enum Theme {
    static let background = Color(red: 11 / 255, green: 13 / 255, blue: 16 / 255)   // #0B0D10
    static let surface = Color(red: 21 / 255, green: 26 / 255, blue: 32 / 255)      // #151A20
    static let panel = surface
    static let accent = Color(red: 0, green: 229 / 255, blue: 229 / 255)             // #00E5E5
    static let teal = Color(red: 0, green: 179 / 255, blue: 166 / 255)               // #00B3A6
    static let yellow = Color(red: 1, green: 210 / 255, blue: 0)                     // #FFD200
    static let good = Color(red: 0.25, green: 0.85, blue: 0.4)
}

/// One-tap switches for the things riders change most.
struct QuickToggles: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var nav: NavigationEngine
    @ObservedObject var music: MusicService

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            // Pick a layout from a menu rather than cycling through all of them.
            Menu {
                Picker("Dash layout", selection: $model.layout.preset) {
                    ForEach(DashPreset.available) { preset in
                        Label(preset.label, systemImage: preset.icon).tag(preset)
                    }
                }
            } label: {
                chipLabel(model.layout.preset.label, icon: model.layout.preset.icon, on: true)
            }
            .buttonStyle(.plain)
            chip("Music", icon: music.enabled ? "music.note" : "speaker.slash.fill", on: music.enabled) {
                music.enabled.toggle()
            }
            if LyricsService.isAvailable, music.enabled {
                chip("Lyrics", icon: "quote.bubble.fill", on: music.showLyrics) { music.showLyrics.toggle() }
            }
            chip(nav.mapMode == .tilted3D ? "3D map" : "2D map", icon: "map.fill", on: nav.mapMode == .tilted3D) {
                nav.mapMode = nav.mapMode == .tilted3D ? .headingUp : .tilted3D
            }
            VoiceChip(voice: nav.voice, label: chipLabel)
            chip("Auto", icon: "arrow.triangle.2.circlepath", on: model.autoConnect) { model.autoConnect.toggle() }
        }
    }

    private func chip(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(title, icon: icon, on: on) }
            .buttonStyle(.plain)
            .animation(.easeInOut(duration: 0.15), value: on)
    }

    private func chipLabel(_ title: String, icon: String, on: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title3)
            Text(LocalizedStringKey(title)).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .padding(.vertical, 12)
        .foregroundStyle(on ? Color.black : Color.primary)
        .background(on ? Theme.accent : Theme.panel, in: RoundedRectangle(cornerRadius: 16))
    }
}

/// Voice on/off chip; observes the voice guide so it updates when toggled elsewhere.
private struct VoiceChip<L: View>: View {
    @ObservedObject var voice: VoiceGuide
    let label: (String, String, Bool) -> L

    var body: some View {
        Button { voice.enabled.toggle() } label: {
            label("Voice", voice.enabled ? "speaker.wave.2.fill" : "speaker.slash.fill", voice.enabled)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func panel() -> some View {
        self.padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}
