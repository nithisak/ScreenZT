// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreLocation

/// Keeps the process alive while streaming with the app in the background or the
/// screen locked, by holding continuous location updates (UIBackgroundModes: location).
/// Without this iOS suspends the app within seconds and the bike sockets drop.
final class BackgroundKeeper: NSObject, CLLocationManagerDelegate {
    var onLog: ((String) -> Void)?
    private let manager = CLLocationManager()
    private var activity: CLBackgroundActivitySession?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    func start() {
        activity = CLBackgroundActivitySession()
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        activity?.invalidate(); activity = nil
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
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onLog?("Location error: \(error.localizedDescription)")
    }
}
