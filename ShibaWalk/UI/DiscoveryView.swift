import CoreLocation
import MapKit
import SwiftUI

struct DiscoveryView: View {
    private enum Filter: String, CaseIterable {
        case walks, parks
        var label: String { AppLanguage.text(self == .walks ? "Spacery" : "Wybiegi dla psów") }
    }

    private enum Place: Hashable, Identifiable {
        case walk(UUID)
        case park(String)
        var id: Self { self }
    }

    private static let krakow = Coordinate(latitude: 50.0616, longitude: 19.9383)

    @ObservedObject var store: WalkSharing
    @StateObject private var location = DiscoveryLocation()
    @AppStorage("discoveryBlockedAuthors") private var blockedAuthors = ""
    @State private var filter = Filter.walks
    @State private var camera = MapCameraPosition.region(region(around: krakow))
    @State private var center = krakow
    @State private var mapCenter = krakow
    @State private var usingMyLocation = false
    @State private var refreshID = 0
    @State private var routes: [PublicWalkSummary] = []
    @State private var loading = false
    @State private var failure = false
    @State private var selected: Place?
    @State private var presented: Place?

    private var blocked: [UUID] {
        blockedAuthors.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }

    private var nearestParks: [DogPark] {
        Array(DogPark.directory.sorted { distance(to: $0.coordinate) < distance(to: $1.coordinate) }.prefix(10))
    }

    private var browseKey: String {
        "\(center.latitude):\(center.longitude):\(blockedAuthors):\(refreshID)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Picker(AppLanguage.text("Miejsca"), selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 5) {
                        overviewMap
                        Link(AppLanguage.text("Dane wybiegów: © OpenStreetMap contributors"),
                             destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                            .font(.caption).foregroundStyle(TrailColor.muted)
                    }
                    controls
                    if filter == .walks { walkResults } else { parkResults }
                }
                .padding(16)
                .frame(maxWidth: 650)
                .frame(maxWidth: .infinity)
            }
            .background(TrailColor.canvas)
            .navigationTitle(AppLanguage.text("Wyszukaj"))
            .navigationBarTitleDisplayMode(.inline)
            .task(id: browseKey) { await search() }
            .onAppear { location.requestIfAuthorized() }
            .onChange(of: location.coordinate) { _, value in
                guard let value else { return }
                selectCenter(value, userLocation: true)
            }
            .onChange(of: selected) { _, item in
                if let item { presented = item }
            }
            .sheet(item: $presented, onDismiss: { selected = nil }) { item in
                NavigationStack {
                    switch item {
                    case .walk(let id):
                        PublicWalkView(store: store, routeID: id, block: { author in
                            var authors = blocked
                            if !authors.contains(author) { authors.append(author) }
                            blockedAuthors = authors.suffix(300).map(\.uuidString).joined(separator: ",")
                            presented = nil
                        })
                    case .park(let id):
                        if let park = DogPark.directory.first(where: { $0.id == id }) {
                            DogParkView(park: park)
                        }
                    }
                }
            }
        }
    }

    private var overviewMap: some View {
        Map(position: $camera, selection: $selected) {
            ForEach(DogPark.directory) { park in
                Marker(park.name, systemImage: "pawprint.fill", coordinate: park.coordinate)
                    .tint(TrailColor.pine)
                    .tag(Place.park(park.id))
            }
            if filter == .walks {
                ForEach(routes) { route in
                    Marker(route.title, systemImage: "figure.walk", coordinate: route.coordinate)
                        .tint(TrailColor.rust)
                        .tag(Place.walk(route.id))
                }
            }
            if let point = location.coordinate {
                Annotation(AppLanguage.text("Ty"), coordinate: .init(latitude: point.latitude, longitude: point.longitude)) {
                    Circle().fill(.blue).frame(width: 11, height: 11).overlay { Circle().strokeBorder(.white, lineWidth: 2) }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: 320)
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .onMapCameraChange(frequency: .onEnd) { change in
            mapCenter = Coordinate(latitude: change.region.center.latitude, longitude: change.region.center.longitude)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { location.request() } label: {
                    Label(AppLanguage.text("Wokół mnie"), systemImage: "location")
                }
                Spacer()
                Button { selectCenter(mapCenter, userLocation: false) } label: {
                    Label(AppLanguage.text("Szukaj tutaj"), systemImage: "arrow.clockwise")
                }
            }
            .font(.subheadline.weight(.semibold))
            Text(AppLanguage.text(usingMyLocation ? "Odległości od Ciebie" : "Odległości od środka wyszukiwania"))
                .font(.caption).foregroundStyle(TrailColor.muted)
            if location.unavailable {
                Text(AppLanguage.text("Lokalizacja niedostępna. Możesz wyszukać obszar na mapie."))
                    .font(.caption).foregroundStyle(TrailColor.muted)
            }
        }
    }

    @ViewBuilder private var walkResults: some View {
        if loading && routes.isEmpty { ProgressView() }
        else if failure {
            ContentUnavailableView(AppLanguage.text("Nie udało się pobrać tras."), systemImage: "wifi.slash")
        } else if routes.isEmpty {
            ContentUnavailableView(AppLanguage.text("Brak publicznych spacerów"), systemImage: "figure.walk")
        }
        ForEach(routes) { route in
            result(route.title, detail: TrailFormat.kilometers(route.distanceMeters) + " km", away: route.metersAway, icon: "figure.walk") {
                presented = .walk(route.id)
            }
        }
    }

    private var parkResults: some View {
        ForEach(nearestParks) { park in
            result(park.name, detail: park.locality, away: distance(to: park.coordinate), icon: "pawprint.fill") {
                presented = .park(park.id)
            }
        }
    }

    private func result(_ name: String, detail: String, away: Double, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(TrailColor.pine).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(TrailColor.muted)
                }
                Spacer(minLength: 4)
                Text(AppLanguage.text("%@ stąd", formattedDistance(away)))
                    .font(.caption).monospacedDigit().foregroundStyle(TrailColor.muted)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func distance(to point: CLLocationCoordinate2D) -> Double {
        center.distance(to: Coordinate(latitude: point.latitude, longitude: point.longitude))
    }

    private func formattedDistance(_ meters: Double) -> String {
        meters < 1_000 ? "\(Int(meters.rounded())) m" : TrailFormat.kilometers(meters) + " km"
    }

    private func selectCenter(_ point: Coordinate, userLocation: Bool) {
        refreshID += 1
        center = point
        usingMyLocation = userLocation
        if userLocation { camera = .region(Self.region(around: point)) }
    }

    private static func region(around point: Coordinate) -> MKCoordinateRegion {
        .init(center: .init(latitude: point.latitude, longitude: point.longitude),
              latitudinalMeters: 8_000, longitudinalMeters: 8_000)
    }

    private func search() async {
        loading = true
        failure = false
        defer { if !Task.isCancelled { loading = false } }
        let current = center
        // Search uses approximate coordinates. The map can still show the precise fix on this phone.
        do {
            let found: [PublicWalkSummary] = try await store.discover("nearby", [
                "p_lat": (current.latitude * 10_000).rounded() / 10_000,
                "p_lon": (current.longitude * 10_000).rounded() / 10_000,
                "p_blocked": blocked.map(\.uuidString)
            ])
            if !Task.isCancelled { routes = found }
        } catch {
            if !Task.isCancelled { failure = true; routes = [] }
        }
    }
}

@MainActor
private final class DiscoveryLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var coordinate: Coordinate?
    @Published private(set) var unavailable = false
    private let manager = CLLocationManager()
    private var pendingPermission = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestIfAuthorized() {
        guard coordinate == nil, authorized else { return }
        manager.requestLocation()
    }

    func request() {
        unavailable = false
        if authorized {
            manager.requestLocation()
        } else if manager.authorizationStatus == .notDetermined {
            pendingPermission = true
            manager.requestWhenInUseAuthorization()
        } else {
            unavailable = true
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard pendingPermission, manager.authorizationStatus != .notDetermined else { return }
        pendingPermission = false
        if authorized { manager.requestLocation() } else { unavailable = true }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let point = locations.last, point.horizontalAccuracy >= 0 else { return }
        coordinate = Coordinate(latitude: point.coordinate.latitude, longitude: point.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        unavailable = true
    }

    private var authorized: Bool { [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) }
}

private struct DogParkView: View {
    let park: DogPark

    private var mapsURL: URL? {
        var url = URLComponents(string: "https://www.google.com/maps/search/")
        url?.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "query", value: "\(park.latitude),\(park.longitude)")
        ]
        return url?.url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(park.locality).font(.subheadline).foregroundStyle(TrailColor.muted)
                Text(park.description)
                ForEach(park.photos) { photo in
                    if let file = Bundle.main.url(forResource: photo.fileName, withExtension: nil),
                       let image = UIImage(contentsOfFile: file.path) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    HStack {
                        Link(photo.credit, destination: photo.source)
                        Link(photo.licenseName, destination: photo.license)
                    }
                    .font(.caption)
                }
                Button(AppLanguage.text("Prowadź na wybieg")) {
                    let item = MKMapItem(placemark: MKPlacemark(coordinate: park.coordinate))
                    item.name = park.name
                    item.openInMaps()
                }
                Link("OpenStreetMap", destination: park.source)
                if let mapsURL {
                    Link("Google Maps", destination: mapsURL)
                }
                if let official = park.official {
                    Link(AppLanguage.text("Informacje zarządcy"), destination: official)
                }
            }
            .frame(maxWidth: 620, alignment: .leading).padding(20)
        }
        .navigationTitle(park.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
