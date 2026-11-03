// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import MapKit

/// Finding a destination: autocomplete while typing, nearby categories, or a pasted
/// Google/Apple Maps link. Everything resolves to an MKMapItem for the preview sheet.
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    enum Category: String, CaseIterable, Identifiable {
        case fuel, convenience, cafe, food, parking
        var id: String { rawValue }
        var label: String {
            switch self {
            case .fuel: return String(localized: "Fuel")
            case .convenience: return String(localized: "7-Eleven")
            case .cafe: return String(localized: "Café")
            case .food: return String(localized: "Food")
            case .parking: return String(localized: "Parking")
            }
        }
        var icon: String {
            switch self {
            case .fuel: return "fuelpump.fill"
            case .convenience: return "basket.fill"
            case .cafe: return "cup.and.saucer.fill"
            case .food: return "fork.knife"
            case .parking: return "parkingsign"
            }
        }
        /// Apple POI category when one exists; otherwise a text query.
        var poi: MKPointOfInterestCategory? {
            switch self {
            case .fuel: return .gasStation
            case .cafe: return .cafe
            case .food: return .restaurant
            case .parking: return .parking
            case .convenience: return nil
            }
        }
    }

    @Published var query = "" { didSet { updateCompleter() } }
    @Published private(set) var suggestions: [MKLocalSearchCompletion] = []
    @Published private(set) var results: [MKMapItem] = []
    @Published private(set) var resultsTitle = ""
    @Published private(set) var busy = false
    @Published var message = ""
    var location: () -> CLLocation? = { nil }

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    // MARK: - Autocomplete

    private func updateCompleter() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        message = ""
        guard !text.isEmpty else {
            suggestions = []
            completer.cancel()
            return
        }
        results = []
        if let loc = location() {
            completer.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 60_000, longitudinalMeters: 60_000)
        }
        completer.queryFragment = text
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        suggestions = Array(completer.results.prefix(8))
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        suggestions = []
    }

    func resolve(_ completion: MKLocalSearchCompletion, done: @escaping (MKMapItem?) -> Void) {
        busy = true
        MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start { [weak self] response, _ in
            self?.busy = false
            done(response?.mapItems.first)
        }
    }

    /// Full search when the rider presses Search on the keyboard.
    func searchAll() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let loc = location() {
            request.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        run(MKLocalSearch(request: request), title: String(localized: "Results for \"\(text)\""), byDistance: false)
    }

    // MARK: - Nearby

    func searchNearby(_ category: Category) {
        query = ""
        let search: MKLocalSearch
        if let poi = category.poi, let loc = location() {
            let request = MKLocalPointsOfInterestRequest(center: loc.coordinate, radius: 6_000)
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [poi])
            search = MKLocalSearch(request: request)
        } else {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = category == .convenience ? "7-Eleven" : category.label
            request.resultTypes = .pointOfInterest
            if let loc = location() {
                request.region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 8_000, longitudinalMeters: 8_000)
            }
            search = MKLocalSearch(request: request)
        }
        run(search, title: String(localized: "\(category.label) nearby"), byDistance: true)
    }

    private func run(_ search: MKLocalSearch, title: String, byDistance: Bool) {
        busy = true
        suggestions = []
        resultsTitle = title
        search.start { [weak self] response, error in
            guard let self else { return }
            self.busy = false
            var items = response?.mapItems ?? []
            if byDistance, let loc = self.location() {
                items.sort { Self.distance(loc, $0) < Self.distance(loc, $1) }
            }
            self.results = Array(items.prefix(12))
            self.message = items.isEmpty ? (error == nil ? String(localized: "Nothing found nearby") : String(localized: "Search failed — check the internet")) : ""
        }
    }

    func clearResults() { results = []; resultsTitle = ""; message = "" }

    func distanceText(_ item: MKMapItem) -> String? {
        guard let loc = location() else { return nil }
        return DashRenderer.distanceText(Self.distance(loc, item))
    }

    private static func distance(_ loc: CLLocation, _ item: MKMapItem) -> CLLocationDistance {
        let c = item.placemark.coordinate
        return loc.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
    }

    // MARK: - Pasted Google / Apple Maps links

    /// Accepts a Google Maps link (including maps.app.goo.gl short links), an Apple Maps link,
    /// or plain "lat, lng" text.
    func place(fromPasted raw: String, done: @escaping (MKMapItem?) -> Void) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = Self.coordinate(in: text) {
            done(Self.item(at: c, name: Self.name(in: text)))
            return
        }
        guard let url = Self.firstURL(in: text) else {
            message = String(localized: "No map location in the copied text")
            done(nil)
            return
        }
        busy = true
        message = String(localized: "Reading link…")
        // Short links redirect to the full URL, which carries the coordinates.
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { [weak self] _, response, _ in
            let final = response?.url?.absoluteString.removingPercentEncoding ?? text
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.message = ""
                if let c = Self.coordinate(in: final) {
                    done(Self.item(at: c, name: Self.name(in: final)))
                } else if let name = Self.name(in: final) {
                    self.query = name
                    self.searchAll()
                    done(nil)
                } else {
                    self.message = String(localized: "Couldn't find a location in that link")
                    done(nil)
                }
            }
        }.resume()
    }

    static func item(at c: CLLocationCoordinate2D, name: String?) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = name ?? String(localized: "Pinned location")
        return item
    }

    private static func coordinate(in text: String) -> CLLocationCoordinate2D? {
        let patterns = [
            #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#,                                       // Google place pin
            #"[?&](?:q|ll|query|daddr|destination|coordinate|center|sll)=(-?\d+\.\d+)\s*,\s*(-?\d+\.\d+)"#,
            #"@(-?\d+\.\d+),(-?\d+\.\d+)"#,                                           // Google map centre
            #"^\s*(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)\s*$"#                         // plain "lat, lng"
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let latR = Range(m.range(at: 1), in: text), let lngR = Range(m.range(at: 2), in: text),
                  let lat = Double(text[latR]), let lng = Double(text[lngR]),
                  abs(lat) <= 90, abs(lng) <= 180 else { continue }
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        }
        return nil
    }

    private static func name(in text: String) -> String? {
        for pattern in [#"/maps/place/([^/@?]+)"#, #"[?&]q=([^&]+)"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(m.range(at: 1), in: text) else { continue }
            let value = text[r].replacingOccurrences(of: "+", with: " ")
            let decoded = value.removingPercentEncoding ?? value
            if !decoded.isEmpty, coordinate(in: decoded) == nil { return decoded }
        }
        return nil
    }

    private static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
    }
}
