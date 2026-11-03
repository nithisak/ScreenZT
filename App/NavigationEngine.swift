// SPDX-License-Identifier: AGPL-3.0-or-later
import MapKit
import UIKit

/// Apple Maps search, routing and turn-by-turn progress, published to the dash via DashState.
/// MKRoute.Step has no maneuver type, so turn arrows are derived from the route geometry.
final class NavigationEngine: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: [MKMapItem] = []
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var summary = ""
    var onLog: ((String) -> Void)?
    var isNavigating: Bool { destination != nil }

    private let state: DashState
    private var route: MKRoute?
    private var stepIndex = 0
    private var location: CLLocation?
    private var lastReroute = Date.distantPast
    private var routing = false
    private var snapshotting = false
    private var lastSnapshot: (time: Date, location: CLLocation)?
    private var snapshotFailed = false

    init(state: DashState) { self.state = state }

    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let location {
            request.region = MKCoordinateRegion(center: location.coordinate,
                                                latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        summary = "Searching…"
        MKLocalSearch(request: request).start { [weak self] response, error in
            guard let self else { return }
            self.results = Array((response?.mapItems ?? []).prefix(6))
            self.summary = error.map { "Search failed: \($0.localizedDescription)" }
                ?? (self.results.isEmpty ? "No results" : "")
        }
    }

    func navigate(to item: MKMapItem) {
        destination = item
        results = []
        route = nil
        stepIndex = 0
        summary = location == nil ? "Waiting for GPS…" : "Routing…"
        requestRoute()
    }

    func stop() {
        destination = nil
        route = nil
        summary = ""
        lastSnapshot = nil
        state.update { $0.nav = nil }
    }

    func update(_ new: CLLocation) {
        location = new
        // GPS jitter reports 1–2 km/h while parked.
        let kmh = max(0, new.speed) * 3.6
        state.update { $0.speedKmh = kmh < 3 ? 0 : kmh }
        if route != nil { advance(new) } else if destination != nil { requestRoute() }
        refreshMap(new)
    }

    private func requestRoute() {
        guard let destination, let location, !routing else { return }
        routing = true
        lastReroute = Date()
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate))
        request.destination = destination
        request.transportType = .automobile
        MKDirections(request: request).calculate { [weak self] response, error in
            guard let self else { return }
            self.routing = false
            guard self.destination != nil else { return }
            guard let route = response?.routes.first else {
                self.summary = "No route: \(error?.localizedDescription ?? "unknown error")"
                return
            }
            self.route = route
            self.stepIndex = 0
            self.summary = "\(DashRenderer.distanceText(route.distance)) · \(Int(route.expectedTravelTime / 60)) min"
            self.lastSnapshot = nil
            if let loc = self.location { self.advance(loc); self.refreshMap(loc) }
        }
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
        let toTurn = loc.distance(from: target)
        let after: CLLocationDistance = arriving ? 0 : steps[(stepIndex + 1)...].reduce(0.0) { $0 + $1.distance }
        let remaining = toTurn + after
        let eta = Date().addingTimeInterval(route.distance > 0 ? route.expectedTravelTime * remaining / route.distance : 0)
        let nav = DashNav(
            instruction: arriving ? (destination?.name ?? "Destination") : steps[stepIndex + 1].instructions,
            distanceToTurn: toTurn, remaining: remaining, eta: eta,
            maneuver: arriving ? .arrive
                : Self.maneuver(fromText: steps[stepIndex + 1].instructions)
                    ?? Self.maneuver(into: steps[stepIndex], outOf: steps[stepIndex + 1]))
        state.update { $0.nav = nav }

        let offCurrent = Self.distance(from: loc, to: steps[stepIndex]) > 60
        let offNext = arriving || Self.distance(from: loc, to: steps[stepIndex + 1]) > 60
        if offCurrent && offNext && Date().timeIntervalSince(lastReroute) > 15 {
            summary = "Rerouting…"
            onLog?("Off route — rerouting")
            requestRoute()
        }
    }

    // MARK: - Map snapshots (heading-up, route drawn on top)

    private func refreshMap(_ loc: CLLocation) {
        let snap = state.snapshot
        guard !snapshotting else { return }
        if let last = lastSnapshot, Date().timeIntervalSince(last.time) < 1.5,
           loc.distance(from: last.location) < 15 { return }
        snapshotting = true
        lastSnapshot = (Date(), loc)

        let mapRect = DashRenderer.rects(frame: snap.frameSize, layout: snap.layout).map
        let options = MKMapSnapshotter.Options()
        options.size = mapRect.size
        options.scale = 1
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        options.pointOfInterestFilter = .excludingAll
        let speedKmh = max(0, loc.speed) * 3.6
        options.camera = MKMapCamera(lookingAtCenter: loc.coordinate,
                                     fromDistance: max(350, min(1600, speedKmh * 14)),
                                     pitch: 0, heading: loc.course >= 0 ? loc.course : 0)
        let coordinates = route.map { Self.coordinates(of: $0.polyline) } ?? []

        MKMapSnapshotter(options: options).start(with: .global(qos: .userInitiated)) { [weak self] snapshot, error in
            guard let self else { return }
            guard let snapshot else {
                DispatchQueue.main.async {
                    self.snapshotting = false
                    if !self.snapshotFailed { self.onLog?("Map snapshot failed: \(error?.localizedDescription ?? "?")") }
                    self.snapshotFailed = true
                }
                return
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: snapshot.image.size, format: format).image { _ in
                snapshot.image.draw(at: .zero)
                guard coordinates.count > 1 else { return }
                let path = UIBezierPath()
                path.move(to: snapshot.point(for: coordinates[0]))
                for c in coordinates.dropFirst() { path.addLine(to: snapshot.point(for: c)) }
                path.lineWidth = 7
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                UIColor(red: 0.2, green: 0.75, blue: 1, alpha: 0.9).setStroke()
                path.stroke()
            }
            self.state.update { $0.map = image.cgImage }
            DispatchQueue.main.async { self.snapshotting = false; self.snapshotFailed = false }
        }
    }

    // MARK: - Geometry

    private static func coordinates(of line: MKPolyline) -> [CLLocationCoordinate2D] {
        let points = line.points()
        return (0..<line.pointCount).map { points[$0].coordinate }
    }

    private static func point(_ line: MKPolyline, _ index: Int) -> CLLocation {
        guard line.pointCount > 0 else { return CLLocation(latitude: 0, longitude: 0) }
        let c = line.points()[min(max(0, index), line.pointCount - 1)].coordinate
        return CLLocation(latitude: c.latitude, longitude: c.longitude)
    }
    private static func start(of step: MKRoute.Step) -> CLLocation { point(step.polyline, 0) }
    private static func end(of step: MKRoute.Step) -> CLLocation { point(step.polyline, step.polyline.pointCount - 1) }

    /// Shortest distance in metres from the rider to the step's polyline (segment projection).
    private static func distance(from loc: CLLocation, to step: MKRoute.Step) -> CLLocationDistance {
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
        if has("u-turn", "u turn", "กลับรถ") { return .uTurn }
        if has("arrive", "destination", "ถึงจุดหมาย", "จุดหมายปลายทาง") { return .arrive }
        if has("slight left", "keep left", "bear left", "ชิดซ้าย", "เบี่ยงซ้าย", "เฉียงซ้าย") { return .slightLeft }
        if has("slight right", "keep right", "bear right", "ชิดขวา", "เบี่ยงขวา", "เฉียงขวา") { return .slightRight }
        if has("sharp left", "หักซ้าย") { return .sharpLeft }
        if has("sharp right", "หักขวา") { return .sharpRight }
        if has("turn left", "เลี้ยวซ้าย") { return .left }
        if has("turn right", "เลี้ยวขวา") { return .right }
        if has("continue", "straight", "head ", "ตรงไป", "ตรงต่อไป", "ขับตรง", "ไปตาม") { return .straight }
        return nil
    }

    private static func maneuver(into a: MKRoute.Step, outOf b: MKRoute.Step) -> DashManeuver {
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
