// Copyright © 2026 nithisak (ScreenZT). All rights reserved. See LICENSE.
import SwiftUI
import MapKit

/// Wraps a map item for `.sheet(item:)`.
struct PlaceSheetItem: Identifiable {
    let id = UUID()
    let item: MKMapItem
}

/// Confirm a destination before navigating: map, address, distance/ETA, Look Around
/// imagery and Apple's place card (photos, hours) when available.
struct PlacePreview: View {
    let item: MKMapItem
    let origin: CLLocation?
    var onNavigate: (MKMapItem) -> Void
    var onSave: (MKMapItem, SavedKind) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition
    @State private var eta = ""
    @State private var lookAround: MKLookAroundScene?
    @State private var detailItem: MKMapItem?
    @State private var savedLabel = ""

    init(item: MKMapItem, origin: CLLocation?, onNavigate: @escaping (MKMapItem) -> Void,
         onSave: @escaping (MKMapItem, SavedKind) -> Void) {
        self.item = item
        self.origin = origin
        self.onNavigate = onNavigate
        self.onSave = onSave
        _camera = State(initialValue: .region(MKCoordinateRegion(center: item.placemark.coordinate,
                                                                  latitudinalMeters: 700, longitudinalMeters: 700)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Map(position: $camera) {
                        Marker(item.name ?? "Destination", coordinate: item.placemark.coordinate).tint(.red)
                        UserAnnotation()
                    }
                    .frame(height: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 18))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name ?? "Destination").font(.title2.bold())
                        if let address = item.placemark.title, !address.isEmpty, address != item.name {
                            Text(address).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !eta.isEmpty {
                            Label(eta, systemImage: "car.fill").font(.subheadline.bold()).foregroundStyle(Theme.good)
                                .padding(.top, 2)
                        }
                    }

                    if let lookAround {
                        LookAroundPreview(initialScene: lookAround)
                            .frame(height: 170)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                    }

                    HStack(spacing: 10) {
                        if #available(iOS 18.0, *) {
                            Button { detailItem = item } label: { Label("Photos & info", systemImage: "photo.on.rectangle") }
                        }
                        if let phone = item.phoneNumber,
                           let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" }) {
                            Link(destination: url) { Label("Call", systemImage: "phone.fill") }
                        }
                        if let site = item.url {
                            Link(destination: site) { Label("Website", systemImage: "safari") }
                        }
                    }
                    .buttonStyle(.bordered)
                    .font(.subheadline)

                    Button {
                        onNavigate(item)
                        dismiss()
                    } label: {
                        Label("Navigate on dash", systemImage: "arrow.triangle.turn.up.right.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.good)

                    HStack {
                        Menu {
                            Button { save(.home, String(localized: "Home")) } label: { Label("Set as Home", systemImage: "house.fill") }
                            Button { save(.work, String(localized: "Work")) } label: { Label("Set as Work", systemImage: "briefcase.fill") }
                            Button { save(.star, String(localized: "Favorites")) } label: { Label("Add to Favorites", systemImage: "star.fill") }
                        } label: {
                            Label("Save place", systemImage: "star")
                        }
                        .buttonStyle(.bordered)
                        if !savedLabel.isEmpty {
                            Text("Saved to \(savedLabel)").font(.caption).foregroundStyle(Theme.good)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Destination")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
            .modifier(PlaceDetailSheet(item: $detailItem))
        }
        .presentationDetents([.large])
        .task { await load() }
    }

    private func save(_ kind: SavedKind, _ label: String) {
        onSave(item, kind)
        savedLabel = label
    }

    private func load() async {
        if let origin {
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin.coordinate))
            request.destination = item
            request.transportType = .automobile
            NavigationEngine.applyRoadRules(request)
            if let response = try? await MKDirections(request: request).calculateETA() {
                let minutes = max(1, Int((response.expectedTravelTime / 60).rounded()))
                let time = minutes >= 60 ? String(localized: "\(minutes / 60) h \(minutes % 60) min") : String(localized: "\(minutes) min")
                eta = "\(time) · \(DashRenderer.distanceText(response.distance))"
            }
        }
        lookAround = try? await MKLookAroundSceneRequest(mapItem: item).scene
    }
}

/// Apple's place card (photos, hours, ratings) on iOS 18+.
private struct PlaceDetailSheet: ViewModifier {
    @Binding var item: MKMapItem?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.mapItemDetailSheet(item: $item)
        } else {
            content
        }
    }
}

/// Tap anywhere on the map to drop a pin, then confirm it.
struct MapPinPicker: View {
    let start: CLLocation?
    var onPick: (MKMapItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition
    @State private var pin: CLLocationCoordinate2D?
    @State private var resolving = false

    init(start: CLLocation?, onPick: @escaping (MKMapItem) -> Void) {
        self.start = start
        self.onPick = onPick
        if let start {
            _camera = State(initialValue: .region(MKCoordinateRegion(center: start.coordinate,
                                                                      latitudinalMeters: 3_000, longitudinalMeters: 3_000)))
        } else {
            _camera = State(initialValue: .userLocation(fallback: .automatic))
        }
    }

    var body: some View {
        NavigationStack {
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()
                    if let pin { Marker("Pin", coordinate: pin).tint(.red) }
                }
                .onTapGesture { point in
                    if let coordinate = proxy.convert(point, from: .local) { pin = coordinate }
                }
            }
            .overlay(alignment: .top) {
                Text(pin == nil ? String(localized: "Tap the map to drop a pin") : String(localized: "Tap again to move the pin"))
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: use) {
                    Label(resolving ? String(localized: "Finding address…") : String(localized: "Use this place"), systemImage: "mappin.and.ellipse")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(pin == nil || resolving)
                .padding(16)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("Pick on map")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
            }
        }
    }

    private func use() {
        guard let pin else { return }
        resolving = true
        // Keep the exact pin; borrow only the name/address from reverse geocoding.
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: pin.latitude, longitude: pin.longitude)) { marks, _ in
            DispatchQueue.main.async {
                resolving = false
                let mark = marks?.first
                let item = PlaceSearch.item(at: pin, name: mark?.name ?? mark?.thoroughfare)
                dismiss()
                onPick(item)
            }
        }
    }
}
