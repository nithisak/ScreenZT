// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import MapKit
import UIKit

/// Apple Maps search, routing and turn-by-turn progress, published to the dash via DashState.
/// Routes come from TomTom (motorcycle, explicit maneuvers) when the build has a key, else
/// Apple Maps, whose steps have no maneuver type: arrows then come from text and geometry.
struct RecentPlace: Codable, Hashable {
    var name: String
    var subtitle: String
    var latitude: Double
    var longitude: Double
}

enum SavedKind: String, Codable { case home, work, star }

struct SavedPlace: Codable, Hashable {
    var kind: SavedKind
    var place: RecentPlace
}

final class NavigationEngine: ObservableObject {
    @Published var query = ""
    @Published private(set) var recents: [RecentPlace] = NavigationEngine.loadRecents()
    @Published private(set) var saved: [SavedPlace] = NavigationEngine.loadSaved()
    /// Next-turn info and route for the phone's Navigation tab (the dash reads DashState).
    @Published private(set) var liveNav: DashNav?
    @Published private(set) var routeLine: MKPolyline?
    var currentLocation: CLLocation? { location }
    @Published private(set) var results: [MKMapItem] = []
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var summary = ""
    /// Offline map download for the Navigation tab: nil when idle, else tiles done / total.
    @Published private(set) var mapDownload: (done: Int, total: Int)?
    /// True once the current route's map has been cached (safe to lock the phone).
    @Published private(set) var mapReady = false
    var onLog: ((String) -> Void)?
    /// Navigation ended on its own (arrival), so the app can relax GPS.
    var onEnded: (() -> Void)?
    private var arrival: DispatchWorkItem?
    var isNavigating: Bool { destination != nil }

    private let state: DashState
    private var route: NavRoute?
    private var stepIndex = 0
    private var location: CLLocation?
    private var lastReroute = Date.distantPast
    private var routing = false
    private var snapshotting = false
    private var snapshotStarted = Date.distantPast
    /// Bumped when a stuck snapshot is abandoned, so its late result is ignored.
    private var snapshotGeneration = 0
    private var lastSnapshot: (time: Date, location: CLLocation)?
    private var snapshotFailed = false
    /// Snapshots need the GPU, which iOS denies in the background; locked, the map is
    /// composed from tiles cached while the app was open.
    private let tiles = MapTileCache()
    /// Spoken prompts (Settings → Voice guidance).
    let voice = VoiceGuide()
    private var tilesCenter: CLLocation?
    private var tilesDark: Bool?
    private var routeCoordinates: [CLLocationCoordinate2D] = [] {
        didSet { routePoints = routeCoordinates.map { MKMapPoint($0) } }
    }
    /// The same route in map points, computed once per route rather than five times a second.
    private var routePoints: [MKMapPoint] = []
    private var drawingOffline = false
    /// Visible map height (metres) per metre of camera distance, measured from flat snapshots.
    private var metersPerDistance = 0.55
    private let composeQueue = DispatchQueue(label: "screenzt.map.compose", qos: .userInitiated)
    private var lastHeading: CLLocationDirection = 0
    /// Camera look-ahead as a fraction of camera distance, tuned per snapshot so the rider
    /// puck settles near `puckTarget` of the map height (clear of the bottom trip pill).
    private var lookAhead = 0.12
    private let puckTarget = 0.7

    enum MapMode: String, CaseIterable, Identifiable {
        case tilted3D = "3D", headingUp = "2D", northUp = "2D North"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .tilted3D: return String(localized: "3D (tilted)")
            case .headingUp: return String(localized: "2D, direction up")
            case .northUp: return String(localized: "2D, north up")
            }
        }
    }
    @Published var mapMode = MapMode(rawValue: UserDefaults.standard.string(forKey: "mapMode") ?? "") ?? .tilted3D {
        didSet {
            UserDefaults.standard.set(mapMode.rawValue, forKey: "mapMode")
            lookAhead = 0.12
            lastSnapshot = nil
            needsCanvas = true
            if let location { refreshMap(location) }
        }
    }

    /// Motorcycles under 400 cc may not use Thai motorways and expressways (and most are
    /// tolled), so routes avoid them unless the rider turns this off.
    @Published var avoidMotorways = UserDefaults.standard.object(forKey: "avoidMotorways") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(avoidMotorways, forKey: "avoidMotorways")
            if destination != nil { route = nil; requestRoute() }
        }
    }

    /// Motorcycle routes from TomTom (when the build has a key); off = Apple Maps routes.
    @Published var useTomTom = UserDefaults.standard.object(forKey: "useTomTom") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(useTomTom, forKey: "useTomTom")
            if destination != nil { route = nil; requestRoute() }
        }
    }

    static func applyRoadRules(_ request: MKDirections.Request) {
        let avoid = UserDefaults.standard.object(forKey: "avoidMotorways") as? Bool ?? true
        request.highwayPreference = avoid ? .avoid : .any
        request.tollPreference = avoid ? .avoid : .any
    }

    init(state: DashState) {
        self.state = state
        tiles.onLog = { [weak self] text in self?.onLog?(text) }
        voice.onLog = { [weak self] text in self?.onLog?(text) }
        tiles.onProgress = { [weak self] progress in
            guard let self else { return }
            self.mapDownload = progress
            if progress == nil, self.destination != nil { self.mapReady = true }
        }
    }

    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let location {
            request.region = MKCoordinateRegion(center: location.coordinate,
                                                latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        summary = String(localized: "Searching…")
        MKLocalSearch(request: request).start { [weak self] response, error in
            guard let self else { return }
            self.results = Array((response?.mapItems ?? []).prefix(6))
            self.summary = error.map { String(localized: "Search failed: \($0.localizedDescription)") }
                ?? (self.results.isEmpty ? String(localized: "No results") : "")
        }
    }

    func navigate(to recent: RecentPlace) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate:
            CLLocationCoordinate2D(latitude: recent.latitude, longitude: recent.longitude)))
        item.name = recent.name
        navigate(to: item)
    }

    func removeRecent(_ recent: RecentPlace) {
        recents.removeAll { $0 == recent }
        Self.saveRecents(recents)
    }

    func navigate(to item: MKMapItem) {
        remember(item)
        onLog?("Navigate to \(item.name ?? "destination")")
        arrival?.cancel(); arrival = nil
        destination = item
        results = []
        route = nil
        stepIndex = 0
        summary = location == nil ? String(localized: "Waiting for GPS…") : String(localized: "Routing…")
        requestRoute()
    }

    static func place(from item: MKMapItem) -> RecentPlace {
        let c = item.placemark.coordinate
        return RecentPlace(name: item.name ?? "Place", subtitle: item.placemark.title ?? "",
                           latitude: c.latitude, longitude: c.longitude)
    }

    static func item(from place: RecentPlace) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate:
            CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)))
        item.name = place.name
        return item
    }

    /// Home and Work hold one place each; stars can be many.
    func save(_ item: MKMapItem, as kind: SavedKind) {
        let place = Self.place(from: item)
        saved.removeAll { ($0.kind == kind && kind != .star) || ($0.kind == .star && $0.place.name == place.name
            && abs($0.place.latitude - place.latitude) < 0.0005 && abs($0.place.longitude - place.longitude) < 0.0005) }
        saved.append(SavedPlace(kind: kind, place: place))
        Self.saveSaved(saved)
        onLog?("Saved \(place.name) as \(kind.rawValue)")
    }

    func removeSaved(_ entry: SavedPlace) {
        saved.removeAll { $0 == entry }
        Self.saveSaved(saved)
    }

    func savedPlace(_ kind: SavedKind) -> SavedPlace? { saved.first { $0.kind == kind } }

    private static let savedKey = "savedPlaces"
    private static func loadSaved() -> [SavedPlace] {
        UserDefaults.standard.data(forKey: savedKey)
            .flatMap { try? JSONDecoder().decode([SavedPlace].self, from: $0) } ?? []
    }
    private static func saveSaved(_ places: [SavedPlace]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: savedKey)
    }

    private func remember(_ item: MKMapItem) {
        let place = Self.place(from: item)
        let c = item.placemark.coordinate
        recents.removeAll { $0.name == place.name && abs($0.latitude - c.latitude) < 0.0005
                            && abs($0.longitude - c.longitude) < 0.0005 }
        recents.insert(place, at: 0)
        if recents.count > 8 { recents.removeLast(recents.count - 8) }
        Self.saveRecents(recents)
    }

    private static let recentsKey = "recentPlaces"
    private static func loadRecents() -> [RecentPlace] {
        UserDefaults.standard.data(forKey: recentsKey)
            .flatMap { try? JSONDecoder().decode([RecentPlace].self, from: $0) } ?? []
    }
    private static func saveRecents(_ places: [RecentPlace]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: recentsKey)
    }

    /// Re-snapshot right away, e.g. after the dash layout changed the map's size.
    func invalidateMap() {
        lastSnapshot = nil
        needsCanvas = true
        if snapshotting { needsRefresh = true } else if let location { refreshMap(location) }
    }
    private var needsRefresh = false

    func stop() {
        if destination != nil { onLog?("Navigation stopped") }
        voice.stop()
        arrival?.cancel(); arrival = nil
        destination = nil
        route = nil
        routeCoordinates = []
        mapReady = false
        summary = ""
        lastSnapshot = nil
        state.update { $0.nav = nil }
        liveNav = nil
        routeLine = nil
        // After the route is gone, so the real fix it restores doesn't re-arm turn prompts.
        if simulating { simulating = false }
        invalidateMap()
    }

    func update(_ new: CLLocation) {
        // Real GPS is ignored while a simulated ride drives the route.
        realLocation = new
        guard !simulating else { return }
        apply(new)
    }
    /// Latest real GPS fix, so the map returns to the rider when a simulated ride ends.
    private var realLocation: CLLocation?

    private func apply(_ new: CLLocation) {
        location = new
        // GPS jitter reports 1–2 km/h while parked.
        let kmh = max(0, new.speed) * 3.6
        state.update { $0.speedKmh = kmh < 3 ? 0 : kmh }
        if route != nil { advance(new) } else if destination != nil { requestRoute() }
        fix = (new, Date())
        // Ignore GPS course wobble of a few degrees, so the map doesn't keep turning slightly.
        let heading = mapHeading(new, speedKmh: kmh)
        var change = (heading - targetHeading).truncatingRemainder(dividingBy: 360)
        if change > 180 { change -= 360 } else if change < -180 { change += 360 }
        if abs(change) > 4 { targetHeading = heading }
        startFrames()
        refreshMap(new)
    }

    private func requestRoute() {
        guard let destination, let location, !routing else { return }
        routing = true
        lastReroute = Date()
        if useTomTom, TomTomRouting.isAvailable {
            let moving = max(0, location.speed) * 3.6 > 5 && location.course >= 0
            TomTomRouting.route(from: location.coordinate, to: destination.placemark.coordinate,
                                avoidMotorways: avoidMotorways, heading: moving ? location.course : nil) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let route):
                    self.routing = false
                    self.use(route)
                case .failure(let error):
                    // No signal for TomTom, or its quota: Apple Maps still gets the rider there.
                    self.onLog?("TomTom route failed (\(error.localizedDescription)) — using Apple Maps")
                    self.requestAppleRoute(from: location, to: destination)
                }
            }
        } else {
            requestAppleRoute(from: location, to: destination)
        }
    }

    private func requestAppleRoute(from location: CLLocation, to destination: MKMapItem) {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate))
        request.destination = destination
        request.transportType = .automobile
        Self.applyRoadRules(request)
        MKDirections(request: request).calculate { [weak self] response, error in
            guard let self else { return }
            self.routing = false
            guard self.destination != nil else { return }
            guard let route = response?.routes.first else {
                self.summary = String(localized: "No route: \(error?.localizedDescription ?? "unknown error")")
                self.onLog?(self.summary)
                return
            }
            self.use(NavRoute(apple: route))
        }
    }

    /// Shared by both routers.
    private func use(_ new: NavRoute) {
        guard destination != nil else { return }
        onLog?("Route \(DashRenderer.distanceText(new.distance)), \(Int(new.expectedTravelTime / 60)) min, \(new.steps.count) steps (\(new.provider))")
        // A reroute keeps the old route until now; a fresh start has none.
        if route == nil { voice.started(distance: new.distance) }
        route = new
        routeLine = new.polyline
        routeCoordinates = Self.coordinates(of: new.polyline)
        routeCursor = 0
        publishedCursor = 0
        maneuvers = [:]
        angles = [:]
        stepStarts = Self.stepStartIndices(new.steps, in: routePoints)
        // Cache the map along the whole route in case the phone is locked for the ride.
        mapReady = false
        simDistance = 0   // a reroute starts from the simulated position
        tiles.prefetch(routeCoordinates, radius: 800, dark: isDark)
        // Nothing new to fetch means the route is already cached.
        if mapDownload == nil { mapReady = true }
        stepIndex = 0
        summary = String(localized: "\(DashRenderer.distanceText(new.distance)) · \(Int(new.expectedTravelTime / 60)) min")
        lastSnapshot = nil
        if let loc = location { advance(loc); refreshMap(loc) }
    }

    private func advance(_ loc: CLLocation) {
        guard let route, !route.steps.isEmpty else { return }
        let steps = route.steps
        // Each step's instruction describes the maneuver at the step's first point.
        while stepIndex + 1 < steps.count, loc.distance(from: Self.start(of: steps[stepIndex + 1])) < 25 {
            stepIndex += 1
        }
        let arriving = stepIndex + 1 >= steps.count
        let target = arriving ? Self.end(of: steps[steps.count - 1]) : Self.start(of: steps[stepIndex + 1])
        turnPoint = MKMapPoint(target.coordinate)
        let toTurn = loc.distance(from: target)
        let after: CLLocationDistance = arriving ? 0 : steps[(stepIndex + 1)...].reduce(0.0) { $0 + $1.distance }
        let remaining = toTurn + after
        let remainingTime = route.distance > 0 ? route.expectedTravelTime * remaining / route.distance : 0
        // "Then" hint when the following maneuver comes within 400 m of this one.
        var then: DashManeuver?
        if !arriving, steps[stepIndex + 1].distance < 400 {
            then = stepIndex + 2 < steps.count ? maneuver(at: stepIndex + 2, of: steps) : .arrive
        }
        let nav = DashNav(
            instruction: arriving ? (destination?.name ?? "Destination") : steps[stepIndex + 1].instructions,
            distanceToTurn: toTurn, remaining: remaining, remainingTime: remainingTime,
            eta: Date().addingTimeInterval(remainingTime),
            maneuver: arriving ? .arrive : maneuver(at: stepIndex + 1, of: steps),
            then: then)
        // One line per upcoming maneuver, so a wrong arrow can be traced to Apple's text.
        let stepKey = "\(ObjectIdentifier(route).hashValue)-\(stepIndex)"
        if stepKey != loggedStep {
            loggedStep = stepKey
            let angle = angles[stepIndex + 1].map { " (turn \(Int($0))°)" } ?? ""
            onLog?("Next: \"\(nav.instruction)\" → \(nav.maneuver)\(angle) in \(Int(toTurn)) m")
        }
        state.update { $0.nav = nav }
        voice.update(key: "\(ObjectIdentifier(route).hashValue)-\(stepIndex)", maneuver: nav.maneuver,
                     instruction: nav.instruction, distance: toTurn, speed: max(0, loc.speed), then: then)
        liveNav = nav

        // Arrived: end navigation a few seconds after "you have arrived", like a car navigator.
        if arriving, toTurn < 30, arrival == nil, let destination {
            onLog?("Arrived at \(destination.name ?? "destination")")
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.destination === destination else { return }
                self.stop()
                self.onEnded?()
            }
            arrival = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
            return
        }
        let offCurrent = Self.distance(from: loc, to: steps[stepIndex]) > 60
        let offNext = arriving || Self.distance(from: loc, to: steps[stepIndex + 1]) > 60
        if offCurrent && offNext && Date().timeIntervalSince(lastReroute) > 15 {
            summary = String(localized: "Rerouting…")
            voice.rerouting()
            onLog?("Off route — rerouting")
            requestRoute()
        }
    }

    // MARK: - Map snapshots (heading-up, route drawn on top)

    /// Dark map from dusk to dawn at the rider's position (fixed hours until there's a GPS fix).
    private var isDark: Bool {
        guard let location else {
            let hour = Calendar.current.component(.hour, from: Date())
            return hour >= 18 || hour < 6
        }
        return Self.sunAltitude(location.coordinate, at: Date()) < -4
    }

    /// Sun's altitude in degrees (NOAA low-precision formulas, good to well under a degree).
    static func sunAltitude(_ c: CLLocationCoordinate2D, at date: Date) -> Double {
        let rad = Double.pi / 180
        let n = date.timeIntervalSince1970 / 86_400 - 10_957.5   // days since J2000.0
        let meanLongitude = (280.460 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let anomaly = (357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360) * rad
        let ecliptic = (meanLongitude + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly)) * rad
        let obliquity = (23.439 - 0.0000004 * n) * rad
        let declination = asin(sin(obliquity) * sin(ecliptic))
        let ascension = atan2(cos(obliquity) * sin(ecliptic), cos(ecliptic))
        let sidereal = (280.46061837 + 360.98564736629 * n).truncatingRemainder(dividingBy: 360)
        let hourAngle = (sidereal + c.longitude) * rad - ascension
        let lat = c.latitude * rad
        return asin(sin(lat) * sin(declination) + cos(lat) * cos(declination) * cos(hourAngle)) / rad
    }

    private func refreshMap(_ loc: CLLocation) {
        let snap = state.snapshot
        let background = UIApplication.shared.applicationState == .background || forceOffline
        if background {
            if !drawingOffline { drawingOffline = true; onLog?("Phone locked: drawing the map from cached tiles") }
        } else {
            drawingOffline = false
        }
        if UIApplication.shared.applicationState != .background {
            // At dusk / dawn the other style is needed: fetch it around the rider and the route.
            if isDark != tilesDark {
                tilesDark = isDark
                tilesCenter = nil
                if !routeCoordinates.isEmpty { tiles.prefetch(routeCoordinates, radius: 800, dark: isDark) }
            }
            if tilesCenter.map({ loc.distance(from: $0) > 800 }) ?? true {
                tilesCenter = loc
                tiles.prefetch([loc.coordinate], radius: 1500, dark: isDark)
            }
            tiles.pump()
        }
        // A snapshot started just before the phone locked may never call back.
        if snapshotting, Date().timeIntervalSince(snapshotStarted) > 8 {
            snapshotting = false
            snapshotGeneration += 1
        }
        guard !snapshotting, mapActive else { return }
        // 2D and locked-phone maps are drawn from tiles by frame(); snapshots are only for 3D,
        // or for 2D while the tiles around the rider are still downloading.
        if usesTiles, !(tilesIncomplete && !background) { return }
        // Refresh often only when moving quickly; parked or slow riding needs far fewer snapshots.
        let nearTurn = (liveNav?.distanceToTurn ?? .greatestFiniteMagnitude) < 400
        let interval: TimeInterval = max(0, loc.speed) * 3.6 > 15 || nearTurn ? 1.5 : 4
        if let last = lastSnapshot, Date().timeIntervalSince(last.time) < interval,
           loc.distance(from: last.location) < 15 { return }
        snapshotting = true
        snapshotStarted = Date()
        lastSnapshot = (Date(), loc)
        let generation = snapshotGeneration

        let mapRect = DashRenderer.rects(frame: snap.frameSize, layout: snap.layout).map
        // Music-only layout has no map to draw.
        guard mapRect.width > 10, mapRect.height > 10 else { snapshotting = false; return }
        let speedKmh = max(0, loc.speed) * 3.6
        let heading = mapMode == .northUp ? 0 : mapHeading(loc, speedKmh: speedKmh)
        let coordinates = routeAhead(loc)
        let rider = loc.coordinate


        let options = MKMapSnapshotter.Options()
        options.size = mapRect.size
        options.scale = 1
        let tilted = mapMode == .tilted3D
        MapTileCache.style(options, dark: isDark, realistic: tilted)
        let distance = cameraDistance(speedKmh: speedKmh, tilted: tilted)
        // Look ahead so the rider sits in the lower part of the map, facing the road.
        let ahead = mapMode == .northUp ? 0 : distance * lookAhead
        options.camera = MKMapCamera(lookingAtCenter: Self.offset(loc.coordinate, meters: ahead, bearing: heading),
                                     fromDistance: distance, pitch: tilted ? 62 : 0, heading: heading)
        let tuneLookAhead = mapMode != .northUp
        let turnCoord = isNavigating ? turnPoint?.coordinate : nil
        // Two points 100 m apart along the heading, to measure the snapshot's scale.
        let probe = (rider, Self.offset(rider, meters: 100, bearing: heading))

        MKMapSnapshotter(options: options).start(with: .global(qos: .userInitiated)) { [weak self] snapshot, error in
            guard let self else { return }
            guard let snapshot else {
                DispatchQueue.main.async {
                    guard generation == self.snapshotGeneration else { return }
                    self.snapshotting = false
                    if !self.snapshotFailed { self.onLog?("Map snapshot failed: \(error?.localizedDescription ?? "?")") }
                    self.snapshotFailed = true
                }
                return
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let size = snapshot.image.size
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                snapshot.image.draw(at: .zero)
                guard coordinates.count > 1 else { return }
                let path = UIBezierPath()
                path.move(to: snapshot.point(for: coordinates[0]))
                for c in coordinates.dropFirst() { path.addLine(to: snapshot.point(for: c)) }
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                path.lineWidth = 16
                UIColor.white.withAlphaComponent(0.9).setStroke()
                path.stroke()
                path.lineWidth = 11
                UIColor(red: 0, green: 229 / 255, blue: 229 / 255, alpha: 1).setStroke()   // ScreenZT cyan
                path.stroke()
                if let turnCoord {
                    // Where to turn, as on the moving 2D map.
                    let c = snapshot.point(for: turnCoord)
                    let dot = UIBezierPath(ovalIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18))
                    UIColor.white.setFill(); dot.fill()
                    dot.lineWidth = 4
                    UIColor(red: 0.05, green: 0.47, blue: 0.30, alpha: 1).setStroke()   // turn-banner green
                    dot.stroke()
                }
            }
            let p = snapshot.point(for: rider)
            let anchor = CGPoint(x: size.width > 0 ? p.x / size.width : 0.5,
                                 y: size.height > 0 ? p.y / size.height : 0.5)
            // Ground metres from top to bottom of a flat snapshot, so the cached-tile map
            // drawn while locked keeps the same zoom.
            let a = snapshot.point(for: probe.0), b = snapshot.point(for: probe.1)
            let probePixels = hypot(b.x - a.x, b.y - a.y)
            let metersTall = !tilted && probePixels > 1 ? Double(size.height) * 100 / probePixels : nil
            DispatchQueue.main.async {
                guard generation == self.snapshotGeneration else { return }
                // A snapshot that finished after the phone locked would jump the map back.
                guard UIApplication.shared.applicationState != .background else { self.snapshotting = false; return }
                self.state.update { $0.map = image.cgImage; $0.mapAnchor = anchor }
                self.snapshotting = false
                self.snapshotFailed = false
                if let metersTall, distance > 0 { self.metersPerDistance = metersTall / distance }
                // Nudge the look-ahead so the puck converges on the target height.
                let below = Double(anchor.y) - 0.5
                if tuneLookAhead {
                    let ratio = below > 0.02 ? (self.puckTarget - 0.5) / below : 1.3
                    self.lookAhead = min(0.8, max(0.02, self.lookAhead * min(1.3, max(0.7, ratio))))
                }
                if self.needsRefresh {
                    self.needsRefresh = false
                    self.invalidateMap()
                }
            }
        }
    }

    // MARK: - Smooth map (2D, and any mode while locked)

    // A north-up "canvas" of cached tiles, larger than the dash map, is drawn only when the
    // rider nears its edge or the zoom changes. Five times a second this publishes a pose
    // (position, velocity, heading and zoom with their targets); every video frame the
    // renderer slides and turns the canvas to the pose at that exact instant and draws the
    // route on top, so the map moves at the full video rate for almost no work.
    private var frameTimer: Timer?
    private var fix: (location: CLLocation, at: Date)?
    private var targetHeading: CLLocationDirection = 0
    private var pose: MapPose?
    private var canvas: (center: MKMapPoint, pointsPerPixel: Double, side: Int, dark: Bool, missing: Int, at: Date)?
    private var needsCanvas = true
    private var composing = false
    private var canvasShown = false
    /// The dash is streaming or the phone preview is open; otherwise no map is drawn at all.
    private var mapActive = false
    /// Tiles around the rider aren't all cached yet; the screen-on 2D map uses snapshots meanwhile.
    private var tilesIncomplete = false

    private var usesTiles: Bool {
        mapMode != .tilted3D || forceOffline || state.snapshot.powerSaver
            || UIApplication.shared.applicationState == .background
    }

    private func startFrames() {
        guard frameTimer == nil else { return }
        frameTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.frame() }
    }

    private func frame() {
        let active = state.snapshot.streaming || state.snapshot.previewing
        if active != mapActive {
            mapActive = active
            if active { needsCanvas = true; lastSnapshot = nil; if let location { refreshMap(location) } }
        }
        guard active else { return }
        guard usesTiles, let fix else {
            // 3D on screen: the snapshot image is the map.
            if canvasShown { canvasShown = false; state.update { $0.mapCanvas = nil; $0.mapPose = nil; $0.mapRoute = [] } }
            return
        }
        let snap = state.snapshot
        let mapRect = DashRenderer.rects(frame: snap.frameSize, layout: snap.layout).map
        guard mapRect.width > 10, mapRect.height > 10 else { return }
        let now = Date()
        let background = UIApplication.shared.applicationState == .background
        let loc = fix.location
        let speed = max(0, loc.speed)
        let perMeter = 1 / MKMetersPerMapPointAtLatitude(loc.coordinate.latitude)

        // Where the rider is now, predicted from a fresh fix (an old one, GPS paused while
        // parked, stays put), and the velocity the renderer extrapolates with.
        var target = MKMapPoint(loc.coordinate)
        var velocity = CGVector.zero
        let age = now.timeIntervalSince(fix.at)
        if speed > 1.5, loc.course >= 0, age < 3 {
            target = MKMapPoint(Self.offset(loc.coordinate, meters: speed * min(1.5, age), bearing: loc.course))
            let rad = loc.course * .pi / 180
            velocity = CGVector(dx: sin(rad) * speed * perMeter, dy: -cos(rad) * speed * perMeter)
        }
        let headingTarget = mapMode == .northUp ? 0 : targetHeading
        // Zoom in 50 m steps; the renderer eases between them.
        let tallTarget = (cameraDistance(speedKmh: speed * 3.6, tilted: false) / 50).rounded() * 50
            * metersPerDistance * perMeter
        let anchor = CGPoint(x: 0.5, y: mapMode == .northUp ? 0.5 : puckTarget)

        // Blend GPS corrections in over a few updates instead of jumping.
        var point = CGPoint(x: target.x, y: target.y)
        var heading = headingTarget, tall = tallTarget
        if let pose {
            let was = pose.point(at: now)
            if hypot(was.x - point.x, was.y - point.y) < 200 * perMeter {
                point = CGPoint(x: was.x + (point.x - was.x) * 0.5, y: was.y + (point.y - was.y) * 0.5)
                heading = pose.heading(at: now)
                tall = pose.pointsTall(at: now)
            }
        }
        let newPose = MapPose(point: point, velocity: velocity, at: now, heading: heading, headingTarget: headingTarget,
                              pointsTall: tall, pointsTallTarget: tallTarget, anchor: anchor)
        pose = newPose
        let here = MKMapPoint(x: point.x, y: point.y).coordinate
        var route: [CGPoint] = []
        var along = 0.0, last: MKMapPoint?
        // The renderer strokes this every frame, so keep just the part that can be visible.
        for c in routeAhead(CLLocation(latitude: here.latitude, longitude: here.longitude)) {
            let p = MKMapPoint(c)
            if let last { along += hypot(p.x - last.x, p.y - last.y) }
            route.append(CGPoint(x: p.x, y: p.y))
            last = p
            if along > tallTarget * 2.5 { break }
        }
        if canvasShown || !tilesIncomplete || background || forceOffline {
            let turn = isNavigating ? turnPoint.map { CGPoint(x: $0.x, y: $0.y) } : nil
            state.update { $0.mapPose = newPose; $0.mapRoute = route; $0.mapTurn = turn }
        }

        // A new canvas when the rider nears its edge, the zoom moved on, or the style changed.
        // The rider sits at `anchor`, not the centre, so the farthest visible corner sets how
        // big the canvas must be for any rotation; the spare ring is room to move and zoom.
        let farCorner = Double(hypot(mapRect.width * max(anchor.x, 1 - anchor.x),
                                     mapRect.height * max(anchor.y, 1 - anchor.y)))
        let side = Int(farCorner * 2 * 1.12 + 200)
        let ppp = tallTarget / Double(mapRect.height)
        let dark = isDark
        var stale = needsCanvas
        if let c = canvas {
            // Distance the rider may move before a visible corner could reach the canvas edge,
            // allowing for the zoom being up to 10 % wider than the canvas was drawn for.
            let reach = (Double(c.side) / 2 - farCorner * 1.1) * c.pointsPerPixel * 0.8
            stale = stale || abs(c.pointsPerPixel / ppp - 1) > 0.08 || c.side != side || c.dark != dark
                || MKMapPoint(x: point.x, y: point.y).distance(to: c.center) * perMeter > reach
                || (c.missing > 0 && now.timeIntervalSince(c.at) > 1)
        } else {
            stale = true
        }
        guard stale, !composing else { return }
        needsCanvas = false
        composing = true
        // Centre a second ahead, so the canvas lasts longer while moving.
        let center = MKMapPoint(x: point.x + Double(velocity.dx), y: point.y + Double(velocity.dy))
        let metersTall = Double(side) * ppp / perMeter
        let showPartial = background || forceOffline
        composeQueue.async { [weak self] in
            guard let self else { return }
            let result = self.tiles.compose(size: CGSize(width: side, height: side), rider: center.coordinate, heading: 0,
                                            metersTall: metersTall, anchor: CGPoint(x: 0.5, y: 0.5), route: [], dark: dark)
            DispatchQueue.main.async {
                self.composing = false
                guard let result else { return }
                self.canvas = (center, ppp, side, dark, result.missing, Date())
                let incomplete = result.missing > 0
                if incomplete != self.tilesIncomplete {
                    self.tilesIncomplete = incomplete
                    if incomplete, !showPartial { self.lastSnapshot = nil; self.refreshMap(loc) }
                }
                // Screen on with holes in the cache: the snapshot map stays up until it fills.
                guard !incomplete || showPartial else {
                    if self.canvasShown { self.canvasShown = false; self.state.update { $0.mapCanvas = nil } }
                    return
                }
                self.canvasShown = true
                let canvas = MapCanvas(image: result.image, center: CGPoint(x: center.x, y: center.y), pointsPerPixel: ppp)
                self.state.update { $0.mapCanvas = canvas }
            }
        }
    }

    // MARK: - Testing without riding

    /// Drives the current route at a steady 40 km/h instead of real GPS, so the whole flow
    /// (turns, zoom, trimming, locked-phone map) can be checked from the sofa.
    @Published var simulating = false {
        didSet {
            guard simulating != oldValue else { return }
            simTimer?.invalidate(); simTimer = nil
            if simulating {
                guard route != nil else { simulating = false; onLog?("Pick a destination first, then simulate"); return }
                simDistance = 0
                onLog?("Simulated ride started (\(Int(simSpeedKmh)) km/h)")
                simTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.simulationTick() }
            } else {
                onLog?("Simulated ride stopped")
                // A parked phone may send no new fix for a long time; without this the map
                // stayed on the last fake position, still "moving" at 40 km/h.
                if let real = realLocation {
                    apply(CLLocation(coordinate: real.coordinate, altitude: real.altitude,
                                     horizontalAccuracy: real.horizontalAccuracy, verticalAccuracy: real.verticalAccuracy,
                                     course: real.course, speed: 0, timestamp: Date()))
                }
                invalidateMap()
            }
        }
    }
    /// Draw the map from cached tiles even with the screen on, to check the locked-phone look.
    @Published var forceOffline = false { didSet { invalidateMap() } }
    private var simTimer: Timer?
    private var simDistance = 0.0
    /// Simulated ride speed (Settings → Testing): 20, 40 or 80 km/h.
    @Published var simSpeedKmh = 40.0
    private var simSpeed: Double { simSpeedKmh / 3.6 }   // m/s

    private func simulationTick() {
        let pts = routeCoordinates.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        guard pts.count > 1 else { return }
        simDistance += simSpeed
        var remaining = simDistance
        for i in 0..<(pts.count - 1) {
            let seg = pts[i].distance(from: pts[i + 1])
            if remaining <= seg {
                let f = seg > 0 ? remaining / seg : 0
                let a = pts[i].coordinate, b = pts[i + 1].coordinate
                let c = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * f,
                                               longitude: a.longitude + (b.longitude - a.longitude) * f)
                let course = (Self.bearing(MKMapPoint(a), MKMapPoint(b)) + 360).truncatingRemainder(dividingBy: 360)
                apply(CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                 course: course, speed: simSpeed, timestamp: Date()))
                return
            }
            remaining -= seg
        }
        onLog?("Simulated ride reached the destination")
        // Arrived: end the route too, or restoring the real position would reroute from home.
        stop()
        onEnded?()
    }

    /// Camera distance in metres: closer when slow, and zooming in as a turn comes up,
    /// like a car navigator.
    /// Camera distance chosen by how much road must be in view ahead of the rider: about
    /// 12 s of riding (200–500 m), and when a turn is within 700 m, the turn itself plus a
    /// little beyond it, so the screen shows the junction the voice is talking about and
    /// zooms in on it as it nears. Build 23 showed only ~150 m ahead and zoomed *in* while
    /// "อีก 300 เมตร เลี้ยวซ้าย" was being said, so the turn wasn't on screen yet.
    private func cameraDistance(speedKmh: Double, tilted: Bool) -> CLLocationDistance {
        var ahead = max(200, min(500, speedKmh / 3.6 * 12))
        if let toTurn = liveNav?.distanceToTurn, toTurn < 700 {
            ahead = max(150, toTurn + 70)
        }
        // Share of the camera distance visible above the rider (who sits at puckTarget).
        // 3D looks along the road, so the same distance shows more of it.
        let share = metersPerDistance * Double(puckTarget) * (tilted ? 1.3 : 1)
        return max(250, min(2_000, ahead / share))
    }

    /// The route from the rider's position onward, so road already ridden drops off the map.
    private func routeAhead(_ loc: CLLocation) -> [CLLocationCoordinate2D] {
        let pts = routePoints
        guard pts.count > 1 else { return routeCoordinates }
        let p = MKMapPoint(loc.coordinate)
        func nearest(_ range: ClosedRange<Int>) -> (distance: Double, index: Int, point: MKMapPoint) {
            var best = (distance: Double.greatestFiniteMagnitude, index: range.lowerBound, point: pts[range.lowerBound])
            for i in range {
                let a = pts[i], b = pts[i + 1]
                let dx = b.x - a.x, dy = b.y - a.y
                let len2 = dx * dx + dy * dy
                let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                let q = MKMapPoint(x: a.x + t * dx, y: a.y + t * dy)
                let d = p.distance(to: q)
                if d < best.distance { best = (d, i, q) }
            }
            return best
        }
        let last = pts.count - 2
        // Usually the rider is a few points past the last match; search the whole route otherwise.
        var best = nearest(max(0, routeCursor - 5)...min(last, routeCursor + 300))
        if best.distance > 150 { best = nearest(0...last) }
        // Off the route: keep the whole remaining line until the reroute arrives.
        guard best.distance < 150 else { return Array(routeCoordinates[min(routeCursor, routeCoordinates.count - 1)...]) }
        routeCursor = best.index
        let ahead = [best.point.coordinate] + routeCoordinates[(best.index + 1)...]
        // The phone's map shows the same trimmed line; republish only when it has moved on a bit.
        if best.index - publishedCursor >= 3 || best.index < publishedCursor {
            publishedCursor = best.index
            routeLine = MKPolyline(coordinates: ahead, count: ahead.count)
        }
        return ahead
    }
    private var routeCursor = 0
    /// Where the next maneuver is, for the marker on the dash map.
    private var turnPoint: MKMapPoint?
    private var publishedCursor = 0

    /// Which way the map faces. GPS course is only valid while moving, so when parked use the
    /// direction of the route ahead (if navigating) or the last course ridden.
    private func mapHeading(_ loc: CLLocation, speedKmh: Double) -> CLLocationDirection {
        if speedKmh > 5, loc.course >= 0 {
            lastHeading = loc.course
        } else if let route, !route.steps.isEmpty {
            let steps = route.steps
            let target = stepIndex + 1 < steps.count ? Self.start(of: steps[stepIndex + 1]) : Self.end(of: steps[steps.count - 1])
            if loc.distance(from: target) > 20 {
                let a = MKMapPoint(loc.coordinate), b = MKMapPoint(target.coordinate)
                lastHeading = (Self.bearing(a, b) + 360).truncatingRemainder(dividingBy: 360)
            }
        }
        return lastHeading
    }

    // MARK: - Maneuvers

    private var maneuvers: [Int: DashManeuver] = [:]
    private var loggedStep = ""

    /// The maneuver at the start of step `i`: Apple's wording first, then the geometry. A turn
    /// that sends the route back the way it came is a U-turn even when the text says "turn
    /// right" (Thai U-turn slots often are, sometimes as two right turns a few metres apart).
    /// Only a turn the same way as the text can become a U-turn: a "left" whose shape reads
    /// as a right-hand reversal is a quirk of the route line, not a U-turn.
    private func maneuver(at i: Int, of steps: [NavRoute.Step]) -> DashManeuver {
        if let known = maneuvers[i] { return known }
        // TomTom says what the maneuver is; no guessing needed.
        if let stated = steps[i].maneuver { maneuvers[i] = stated; return stated }
        var m = Self.maneuver(fromText: steps[i].instructions)
            ?? (i > 0 ? Self.maneuver(into: steps[i - 1], outOf: steps[i]) : .straight)
        let rightward = [.right, .sharpRight, .slightRight].contains(m)
        let leftward = [.left, .sharpLeft, .slightLeft].contains(m)
        if rightward || leftward {
            // Look past the next maneuver only when it comes almost at once (the second half
            // of a two-turn U-turn); otherwise two separate turns around a block would match.
            let short = steps[i].distance < 40
            let ahead = short ? 90 : min(90, steps[i].distance)
            if ahead >= 25, i < stepStarts.count,
               let turn = Self.headingChange(at: stepStarts[i], in: routePoints, after: ahead) {
                angles[i] = turn
                if rightward ? turn > 155 : turn < -155 {
                    m = .uTurn
                    if short, i + 1 < steps.count { maneuvers[i + 1] = .uTurn }
                }
            }
        }
        maneuvers[i] = m
        return m
    }
    /// Measured turn angle per step, for the log.
    private var angles: [Int: Double] = [:]
    /// Index in `routePoints` where each step starts. Found in order along the route: a route
    /// with a U-turn drives the same road twice, and the nearest point could belong to the
    /// other pass, facing the other way — that turned build 22's left turns into U-turns.
    private var stepStarts: [Int] = []

    private static func stepStartIndices(_ steps: [NavRoute.Step], in pts: [MKMapPoint]) -> [Int] {
        var result: [Int] = [], from = 0
        for step in steps {
            let p = MKMapPoint(start(of: step).coordinate)
            var best = from, bestD = Double.greatestFiniteMagnitude
            var j = from
            // The first close match going forward, not the closest anywhere.
            while j < pts.count {
                let d = pts[j].distance(to: p)
                if d < bestD { best = j; bestD = d }
                if bestD < 3 || (bestD < 30 && d > bestD + 60) { break }
                j += 1
            }
            result.append(best)
            from = best
        }
        return result
    }

    /// Change of direction in degrees (−180…180, + = clockwise) between the 40 m of route
    /// leading to the point and the stretch from 15 m to `after` m past it. Positions are
    /// interpolated along the line, so sparse or duplicated vertices don't skew it, and the
    /// junction itself (where route lines wiggle) is skipped.
    private static func headingChange(at k: Int, in pts: [MKMapPoint], after: Double) -> Double? {
        guard pts.count > 2, pts.indices.contains(k),
              let back = along(pts, from: k, meters: -40), let near = along(pts, from: k, meters: 15),
              let far = along(pts, from: k, meters: after) else { return nil }
        var turn = bearing(near, far) - bearing(back, pts[k])
        while turn > 180 { turn -= 360 }
        while turn < -180 { turn += 360 }
        return turn
    }

    /// The point `meters` along the line from vertex `k` (negative = backwards), or nil when
    /// the line ends first.
    private static func along(_ pts: [MKMapPoint], from k: Int, meters: Double) -> MKMapPoint? {
        let step = meters < 0 ? -1 : 1
        var left = abs(meters), i = k
        while i + step >= 0, i + step < pts.count {
            let a = pts[i], b = pts[i + step]
            let d = a.distance(to: b)
            if d >= left, d > 0 {
                let f = left / d
                return MKMapPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
            }
            left -= d
            i += step
        }
        return nil
    }

    // MARK: - Geometry

    private static func offset(_ c: CLLocationCoordinate2D, meters: Double, bearing: Double) -> CLLocationCoordinate2D {
        let d = meters / 6_371_000, b = bearing * .pi / 180
        let lat1 = c.latitude * .pi / 180, lon1 = c.longitude * .pi / 180
        let lat2 = asin(sin(lat1) * cos(d) + cos(lat1) * sin(d) * cos(b))
        let lon2 = lon1 + atan2(sin(b) * sin(d) * cos(lat1), cos(d) - sin(lat1) * sin(lat2))
        return CLLocationCoordinate2D(latitude: lat2 * 180 / .pi, longitude: lon2 * 180 / .pi)
    }

    private static func coordinates(of line: MKPolyline) -> [CLLocationCoordinate2D] {
        let points = line.points()
        return (0..<line.pointCount).map { points[$0].coordinate }
    }

    private static func point(_ line: MKPolyline, _ index: Int) -> CLLocation {
        guard line.pointCount > 0 else { return CLLocation(latitude: 0, longitude: 0) }
        let c = line.points()[min(max(0, index), line.pointCount - 1)].coordinate
        return CLLocation(latitude: c.latitude, longitude: c.longitude)
    }
    private static func start(of step: NavRoute.Step) -> CLLocation { point(step.polyline, 0) }
    private static func end(of step: NavRoute.Step) -> CLLocation { point(step.polyline, step.polyline.pointCount - 1) }

    /// Shortest distance in metres from the rider to the step's polyline (segment projection).
    private static func distance(from loc: CLLocation, to step: NavRoute.Step) -> CLLocationDistance {
        let line = step.polyline
        let p = MKMapPoint(loc.coordinate)
        let pts = line.points()
        guard line.pointCount > 1 else {
            return line.pointCount == 1 ? p.distance(to: pts[0]) : .greatestFiniteMagnitude
        }
        var best = CLLocationDistance.greatestFiniteMagnitude
        for i in 0..<(line.pointCount - 1) {
            let a = pts[i], b = pts[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
            best = min(best, p.distance(to: MKMapPoint(x: a.x + t * dx, y: a.y + t * dy)))
        }
        return best
    }

    private static func bearing(_ a: MKMapPoint, _ b: MKMapPoint) -> Double {
        atan2(b.x - a.x, a.y - b.y) * 180 / .pi   // map y grows southwards
    }

    /// Apple's localized instruction is the most reliable maneuver source; geometry is the fallback.
    private static func maneuver(fromText text: String) -> DashManeuver? {
        let t = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        if has("u-turn", "u turn", "uturn", "กลับรถ", "ยูเทิร์น", "กลับตัว", "กลับหลัง") { return .uTurn }
        if has("arrive", "destination", "ถึงจุดหมาย", "จุดหมายปลายทาง", "ปลายทาง") { return .arrive }
        if has("slight left", "keep left", "bear left", "ชิดซ้าย", "เบี่ยงซ้าย", "เฉียงซ้าย") { return .slightLeft }
        if has("slight right", "keep right", "bear right", "ชิดขวา", "เบี่ยงขวา", "เฉียงขวา") { return .slightRight }
        if has("sharp left", "หักซ้าย") { return .sharpLeft }
        if has("sharp right", "หักขวา") { return .sharpRight }
        if has("turn left", "เลี้ยวซ้าย") { return .left }
        if has("turn right", "เลี้ยวขวา") { return .right }
        if has("continue", "straight", "head ", "ตรงไป", "ตรงต่อไป", "ขับตรง", "ไปตาม") { return .straight }
        return nil
    }

    private static func maneuver(into a: NavRoute.Step, outOf b: NavRoute.Step) -> DashManeuver {
        let la = a.polyline, lb = b.polyline
        guard la.pointCount >= 2, lb.pointCount >= 2 else { return .straight }
        let pa = la.points(), pb = lb.points()
        var turn = bearing(pb[0], pb[1]) - bearing(pa[la.pointCount - 2], pa[la.pointCount - 1])
        while turn > 180 { turn -= 360 }
        while turn < -180 { turn += 360 }
        switch turn {
        case ..<(-150), 150...: return .uTurn
        case ..<(-100): return .sharpLeft
        case ..<(-35): return .left
        case ..<(-12): return .slightLeft
        case ...12: return .straight
        case ...35: return .slightRight
        case ...100: return .right
        default: return .sharpRight
        }
    }
}
