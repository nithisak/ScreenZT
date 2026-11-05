// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import CoreLocation

/// Keeps the process alive while streaming with the app in the background or the
/// screen locked, by holding continuous location updates (UIBackgroundModes: location).
/// Without this iOS suspends the app within seconds and the bike sockets drop.
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    var onLog: ((String) -> Void)?
    /// GPS fixes for the dash map, speed and navigation (delivered on the main thread).
    var onLocation: ((CLLocation) -> Void)?
    private let manager = CLLocationManager()
    private var activity: CLBackgroundActivitySession?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    func start() {
        if activity == nil { activity = CLBackgroundActivitySession() }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    /// Full GPS accuracy only while navigating; otherwise a cheaper mode that still moves the map.
    func setPrecise(_ precise: Bool) {
        manager.desiredAccuracy = precise ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = precise ? 5 : 15
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        activity?.invalidate(); activity = nil
    }

    /// At launch when nothing needs location: a background-activity session left by a
    /// previous run (app swiped away while streaming) keeps iOS's blue location arrow up and
    /// can get the app relaunched; take it over and end it.
    func clear() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        (activity ?? CLBackgroundActivitySession()).invalidate()
        activity = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            onLog?("Background keep-alive active (location)")
        case .denied, .restricted:
            onLog?("Location denied — streaming stops when the app leaves the foreground")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let last = locations.last { onLocation?(last) }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onLog?("Location error: \(error.localizedDescription)")
    }
}
