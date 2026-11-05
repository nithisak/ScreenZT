// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import MapKit

/// A route as the navigation engine uses it, from either Apple Maps or TomTom. Each step's
/// instruction describes the maneuver at the step's first point.
struct NavRoute {
    struct Step {
        var instructions: String
        var polyline: MKPolyline
        var distance: CLLocationDistance
        /// The maneuver as the router states it (TomTom). Nil for Apple, whose steps carry
        /// only text: the engine then reads the text and the route's shape.
        var maneuver: DashManeuver?
    }

    var polyline: MKPolyline
    var distance: CLLocationDistance
    var expectedTravelTime: TimeInterval
    var steps: [Step]
    /// For the log: "TomTom motorcycle" or "Apple".
    var provider: String
    /// Changes with every new route (reroutes included), to re-arm per-step prompts.
    let id = UUID()

    init(apple route: MKRoute) {
        polyline = route.polyline
        distance = route.distance
        expectedTravelTime = route.expectedTravelTime
        steps = route.steps.map { Step(instructions: $0.instructions, polyline: $0.polyline, distance: $0.distance) }
        provider = "Apple"
    }

    init(polyline: MKPolyline, distance: CLLocationDistance, expectedTravelTime: TimeInterval,
         steps: [Step], provider: String) {
        self.polyline = polyline
        self.distance = distance
        self.expectedTravelTime = expectedTravelTime
        self.steps = steps
        self.provider = provider
    }
}

/// Motorcycle routes from TomTom's Routing API, with Thai turn instructions and an explicit
/// maneuver for every turn (Apple's public API gives text only, so arrows were guesswork).
/// The key comes from the build (GitHub secret TOMTOM_API_KEY → Info.plist TomTomAPIKey).
enum TomTomRouting {
    static var apiKey: String {
        let key = Bundle.main.object(forInfoDictionaryKey: "TomTomAPIKey") as? String ?? ""
        // An unexpanded "$(TOMTOM_API_KEY)" means the build had no key.
        return key.hasPrefix("$(") ? "" : key.trimmingCharacters(in: .whitespaces)
    }
    static var isAvailable: Bool { !apiKey.isEmpty }

    private static let thai = Locale.preferredLanguages.first?.hasPrefix("th") ?? false

    enum Failure: LocalizedError {
        case noKey, http(Int), noRoute
        var errorDescription: String? {
            switch self {
            case .noKey: return "no TomTom key in this build"
            case .http(let code): return "TomTom HTTP \(code)"
            case .noRoute: return "TomTom found no route"
            }
        }
    }

    /// `heading` (degrees) tells TomTom which way the bike is facing, so a reroute doesn't
    /// start with a U-turn the rider can't make.
    static func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, avoidMotorways: Bool,
                      heading: Double?, completion: @escaping (Result<NavRoute, Error>) -> Void) {
        guard isAvailable else { return completion(.failure(Failure.noKey)) }
        var parts = URLComponents(string: String(format: "https://api.tomtom.com/routing/1/calculateRoute/%.6f,%.6f:%.6f,%.6f/json",
                                                 from.latitude, from.longitude, to.latitude, to.longitude))!
        var query = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "travelMode", value: "motorcycle"),
            URLQueryItem(name: "routeType", value: "fastest"),
            URLQueryItem(name: "traffic", value: "true"),
            URLQueryItem(name: "instructionsType", value: "text"),
            URLQueryItem(name: "language", value: thai ? "th-TH" : "en-GB"),
        ]
        if avoidMotorways {
            query.append(URLQueryItem(name: "avoid", value: "motorways"))
            query.append(URLQueryItem(name: "avoid", value: "tollRoads"))
        }
        if let heading { query.append(URLQueryItem(name: "vehicleHeading", value: String(Int(heading.rounded()) % 360))) }
        parts.queryItems = query
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 12
        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: Result<NavRoute, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(Failure.http(http.statusCode))
            } else if let data, let route = try? parse(data) {
                result = .success(route)
            } else {
                result = .failure(Failure.noRoute)
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    // MARK: - Response

    private struct Response: Decodable { let routes: [Route] }
    private struct Route: Decodable {
        let summary: Summary
        let legs: [Leg]
        let guidance: Guidance?
    }
    private struct Summary: Decodable { let lengthInMeters: Double; let travelTimeInSeconds: Double }
    private struct Leg: Decodable { let points: [Point] }
    private struct Point: Decodable { let latitude: Double; let longitude: Double }
    private struct Guidance: Decodable { let instructions: [Instruction] }
    private struct Instruction: Decodable {
        let pointIndex: Int
        let routeOffsetInMeters: Double
        let maneuver: String?
        let message: String?
    }

    private static func parse(_ data: Data) throws -> NavRoute {
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let r = decoded.routes.first else { throw Failure.noRoute }
        let coords = r.legs.flatMap { $0.points }.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        guard coords.count > 1 else { throw Failure.noRoute }
        let last = coords.count - 1
        let instructions = (r.guidance?.instructions ?? []).sorted { $0.pointIndex < $1.pointIndex }
        var steps: [NavRoute.Step] = []
        for (k, ins) in instructions.enumerated() {
            let start = min(max(0, ins.pointIndex), last)
            let next = k + 1 < instructions.count ? instructions[k + 1] : nil
            let end = min(max(start, next?.pointIndex ?? last), last)
            let slice = Array(coords[start...end])
            let length = (next?.routeOffsetInMeters ?? r.summary.lengthInMeters) - ins.routeOffsetInMeters
            steps.append(NavRoute.Step(instructions: text(for: ins), polyline: MKPolyline(coordinates: slice, count: slice.count),
                                       distance: max(0, length), maneuver: maneuver(ins.maneuver)))
        }
        if steps.isEmpty {
            steps = [NavRoute.Step(instructions: "", polyline: MKPolyline(coordinates: coords, count: coords.count),
                                   distance: r.summary.lengthInMeters, maneuver: .straight)]
        }
        return NavRoute(polyline: MKPolyline(coordinates: coords, count: coords.count),
                        distance: r.summary.lengthInMeters, expectedTravelTime: r.summary.travelTimeInSeconds,
                        steps: steps, provider: "TomTom motorcycle")
    }

    /// TomTom's own sentence, except arrival: "คุณมาถึงแล้ว…" would be said 100 m early.
    private static func text(for ins: Instruction) -> String {
        switch ins.maneuver {
        case "ARRIVE_LEFT": return thai ? "จุดหมายอยู่ทางซ้าย" : "Your destination is on the left"
        case "ARRIVE_RIGHT": return thai ? "จุดหมายอยู่ทางขวา" : "Your destination is on the right"
        case "ARRIVE": return thai ? "ถึงจุดหมาย" : "Arrive at your destination"
        default: return ins.message ?? ""
        }
    }

    /// TomTom maneuver codes → dash arrows. Unknown or direction-less ones (motorway entry,
    /// exit) return nil and the engine works them out from the route's shape.
    private static func maneuver(_ code: String?) -> DashManeuver? {
        switch code ?? "" {
        case "ARRIVE", "ARRIVE_LEFT", "ARRIVE_RIGHT": return .arrive
        case "DEPART", "STRAIGHT", "FOLLOW", "ROUNDABOUT_CROSS", "SWITCH_PARALLEL_ROAD", "SWITCH_MAIN_ROAD",
             "TAKE_FERRY", "WAYPOINT_REACHED", "WAYPOINT_LEFT", "WAYPOINT_RIGHT": return .straight
        case "KEEP_LEFT", "BEAR_LEFT", "MOTORWAY_EXIT_LEFT": return .slightLeft
        case "KEEP_RIGHT", "BEAR_RIGHT", "MOTORWAY_EXIT_RIGHT": return .slightRight
        case "TURN_LEFT", "ROUNDABOUT_LEFT": return .left
        case "TURN_RIGHT", "ROUNDABOUT_RIGHT": return .right
        case "SHARP_LEFT": return .sharpLeft
        case "SHARP_RIGHT": return .sharpRight
        case "MAKE_UTURN", "TRY_MAKE_UTURN", "ROUNDABOUT_BACK": return .uTurn
        default: return nil
        }
    }
}
