import CoreLocation
import MapKit
import SwiftUI

struct DiscoveryView: View {
    private enum Filter: String, CaseIterable {
        case walks, parks, vets
        var label: String {
            switch self {
            case .walks: AppLanguage.text("Spacery")
            case .parks: AppLanguage.text("Wybiegi")
            case .vets: AppLanguage.text("Weterynarze")
            }
        }
    }

    private enum Place: Hashable, Identifiable {
        case walk(UUID)
        case park(String)
        case vet(String)
        var id: Self { self }
    }

    private static let krakow = Coordinate(latitude: 50.0616, longitude: 19.9383)

    @ObservedObject var model: WalkModel
    let showFollowMap: () -> Void
    private var store: WalkSharing { model.sharing }
    @State private var showsFavorites = false
    @State private var followsAfterDismissal = false
    @State private var awaitsPermissionForFollowing = false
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
        parks(near: center).prefix(10).map(\.park)
    }

    private func parks(near origin: Coordinate) -> [(park: DogPark, distance: Double)] {
        DogPark.directory.lazy.filter { abs($0.latitude - origin.latitude) < 0.1 && abs($0.longitude - origin.longitude) < 0.17 }.map { park in
            (park, origin.distance(to: Coordinate(latitude: park.latitude, longitude: park.longitude)))
        }
        .filter { $0.1 <= 10_000 }
        .sorted { $0.1 < $1.1 }
    }

    private func veterinarians(near origin: Coordinate) -> [(vet: Veterinarian, distance: Double)] {
        Veterinarian.directory.lazy.filter { abs($0.latitude - origin.latitude) < 0.14 && abs($0.longitude - origin.longitude) < 0.25 }.map { vet in
            (vet, origin.distance(to: Coordinate(latitude: vet.latitude, longitude: vet.longitude)))
        }
        .filter { $0.1 <= 15_000 }
        .sorted { $0.1 < $1.1 }
    }

    private var browseKey: String {
        "\(filter.rawValue):\(center.latitude):\(center.longitude):\(blockedAuthors):\(refreshID)"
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
                        Link("© OpenStreetMap contributors · ODbL",
                             destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                            .font(.caption).foregroundStyle(TrailColor.muted)
                    }
                    controls
                    if filter == .walks {
                        Button { showsFavorites = true } label: {
                            Label(AppLanguage.text("Moje ulubione"), systemImage: "heart.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                    switch filter {
                    case .walks: walkResults
                    case .parks: parkResults
                    case .vets: veterinaryResults
                    }
                }
                .padding(16)
                .frame(maxWidth: 650)
                .frame(maxWidth: .infinity)
            }
            .background(TrailColor.canvas)
            .navigationTitle(AppLanguage.text("Wyszukaj"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { DogContextPicker(store: store) } }
            .task(id: browseKey) { if filter == .walks { await search() } }
            .onAppear {
                if !store.isReviewAccount { location.requestIfAuthorized() }
            }
            .onChange(of: location.coordinate) { _, value in
                guard let value else { return }
                selectCenter(value, userLocation: true)
            }
            .onChange(of: model.current?.id) { _, id in
                guard awaitsPermissionForFollowing, id != nil else { return }
                awaitsPermissionForFollowing = false
                if model.current?.referenceRoute != nil { showFollowMap() }
            }
            .alert("Shiba Walk", isPresented: Binding(get: { model.notice != nil },
                                                     set: { if !$0 { model.notice = nil } })) {
                Button("OK", role: .cancel) { model.notice = nil }
            } message: { Text(model.notice ?? "") }
            .onChange(of: selected) { _, item in
                if let item { presented = item }
            }
            .sheet(isPresented: $showsFavorites, onDismiss: openFollowMapIfNeeded) {
                NavigationStack {
                    FavoriteWalksView(model: model, blocked: blocked) { detail in
                        model.follow(detail)
                        followsAfterDismissal = true
                        showsFavorites = false
                    }
                }
            }
            .sheet(item: $presented, onDismiss: {
                selected = nil
                openFollowMapIfNeeded()
            }) { item in
                NavigationStack {
                    switch item {
                    case .walk(let id):
                        PublicWalkView(store: store, routeID: id, block: { author in
                            var authors = blocked
                            if !authors.contains(author) { authors.append(author) }
                            blockedAuthors = authors.suffix(300).map(\.uuidString).joined(separator: ",")
                            presented = nil
                        }, followingCurrent: model.current != nil, follow: { detail in
                            model.follow(detail)
                            followsAfterDismissal = true
                            presented = nil
                        })
                    case .park(let id):
                        if let park = DogPark.directory.first(where: { $0.id == id }) {
                            DogParkView(park: park, store: store)
                        }
                    case .vet(let id):
                        if let vet = Veterinarian.directory.first(where: { $0.id == id }) {
                            VeterinarianView(vet: vet, store: store)
                        }
                    }
                }
            }
        }
    }

    private func openFollowMapIfNeeded() {
        guard followsAfterDismissal else { return }
        followsAfterDismissal = false
        if model.current?.referenceRoute != nil { showFollowMap() }
        else { awaitsPermissionForFollowing = model.awaitsLocationForFollowing }
    }

    private var overviewMap: some View {
        Map(position: $camera, selection: $selected) {
            if filter == .vets {
                ForEach(veterinarians(near: mapCenter).prefix(20).map(\.vet)) { vet in
                    Marker(vet.name, systemImage: "cross.case.fill", coordinate: vet.coordinate)
                        .tint(TrailColor.pine)
                        .tag(Place.vet(vet.id))
                }
            } else {
                ForEach(parks(near: mapCenter).prefix(40).map(\.park)) { park in
                    Marker(park.name, systemImage: "pawprint.fill", coordinate: park.coordinate)
                        .tint(TrailColor.pine)
                        .tag(Place.park(park.id))
                }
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
            Text(AppLanguage.text(filter == .walks ? "Trasy w promieniu 10 km"
                                  : usingMyLocation ? "Odległości od Ciebie" : "Odległości od środka wyszukiwania"))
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

    @ViewBuilder private var parkResults: some View {
        let nearby = nearestParks
        if nearby.isEmpty {
            ContentUnavailableView(AppLanguage.text("Brak wybiegów w pobliżu"), systemImage: "pawprint")
        }
        ForEach(nearby) { park in
            result(park.name, detail: park.locality, away: distance(to: park.coordinate), icon: "pawprint.fill") {
                presented = .park(park.id)
            }
        }
    }

    @ViewBuilder private var veterinaryResults: some View {
        let nearby = veterinarians(near: center)
        if nearby.isEmpty {
            ContentUnavailableView(AppLanguage.text("Brak weterynarzy w pobliżu"), systemImage: "cross.case")
        }
        ForEach(nearby.prefix(10).map(\.vet)) { vet in
            result(vet.name, detail: vet.displayAddress,
                   away: distance(to: vet.coordinate), icon: "cross.case.fill") {
                presented = .vet(vet.id)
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

private struct VeterinarianView: View {
    let vet: Veterinarian
    @ObservedObject var store: WalkSharing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(vet.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Label(vet.displayAddress, systemImage: "mappin")
                    .foregroundStyle(TrailColor.muted)
                if let url = vet.phoneURL {
                    Link(destination: url) { Label(vet.phone, systemImage: "phone.fill") }
                        .buttonStyle(TrailButton())
                }
                Link(destination: vet.website) {
                    Label(AppLanguage.text("Strona internetowa"), systemImage: "globe")
                }
                .buttonStyle(.bordered)
                Button(AppLanguage.text("Prowadź mnie"), systemImage: "location.fill") {
                    let item = MKMapItem(placemark: MKPlacemark(coordinate: vet.coordinate))
                    item.name = vet.name
                    item.openInMaps()
                }
                .buttonStyle(.bordered)
                if let source = vet.source {
                    Link(destination: source) { Label("OpenStreetMap", systemImage: "arrow.up.right.square") }
                        .font(.footnote)
                }
                CommunityView(store: store, target: "vet:" + vet.id)
            }
            .padding(20)
            .frame(maxWidth: 570, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(TrailColor.canvas.ignoresSafeArea())
        .navigationTitle(AppLanguage.text("Weterynarz"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(AppLanguage.text("Gotowe")) { dismiss() }
        }
    }
}

private struct DogParkView: View {
    let park: DogPark
    @ObservedObject var store: WalkSharing
    @State private var communityPhotos: [Data] = []

    private var mapsURL: URL? {
        var url = URLComponents(string: "https://www.google.com/maps/search/")
        url?.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "query", value: "\(park.latitude),\(park.longitude)")
        ]
        return url?.url
    }

    private var catalogImages: [UIImage] { park.photos.compactMap(loadImage) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                VStack(alignment: .leading, spacing: 9) {
                    Label(park.locality, systemImage: "mappin")
                        .font(.subheadline.weight(.medium)).foregroundStyle(TrailColor.muted)
                    Text(park.name)
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(park.description)
                        .font(.body)
                        .lineSpacing(5)
                }
                navigationActions
                if !park.photos.isEmpty || !communityPhotos.isEmpty { gallery }
                Divider()
                CommunityView(store: store, target: "park:" + park.id, isPark: true) { communityPhotos = $0 }
                VStack(alignment: .leading, spacing: 12) {
                    if let official = park.official {
                        Link(destination: official) {
                            Label(AppLanguage.text("Informacje zarządcy"), systemImage: "info.circle")
                        }
                    }
                    Link(destination: park.source) {
                        Label("OpenStreetMap", systemImage: "arrow.up.right.square")
                    }
                }
                .font(.footnote.weight(.medium))
            }
            .foregroundStyle(TrailColor.ink)
            .frame(maxWidth: 620, alignment: .leading)
            .padding(18)
            .frame(maxWidth: .infinity)
        }
        .background(TrailColor.canvas.ignoresSafeArea())
        .navigationTitle(AppLanguage.text("Wybieg dla psów"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var hero: some View {
        if let image = catalogImages.first ?? communityPhotos.first.flatMap(UIImage.init(data:)) {
            GeometryReader { geometry in
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .accessibilityLabel(AppLanguage.text("Zdjęcie wybiegu"))
        } else {
            DogParkIllustration()
                .frame(height: 190)
        }
    }

    private var navigationActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { mapLinks }
            VStack(alignment: .leading, spacing: 10) { mapLinks }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    @ViewBuilder
    private var mapLinks: some View {
        Button {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: park.coordinate))
            item.name = park.name
            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
        } label: {
            Label(AppLanguage.text("Prowadź pieszo"), systemImage: "location.fill")
        }
        if let mapsURL {
            Link(destination: mapsURL) {
                Label("Google Maps", systemImage: "mappin.circle.fill")
                    .symbolRenderingMode(.multicolor)
            }
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AppLanguage.text("Zdjęcia wybiegu")).font(.headline)
            if !park.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(park.photos) { photo in
                            if let image = loadImage(photo) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: 170, height: 125)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    Link(photo.credit, destination: photo.source)
                                    Link(photo.licenseName, destination: photo.license)
                                }
                                .font(.caption)
                                .frame(width: 170, alignment: .leading)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if !communityPhotos.isEmpty { CommunityPhotos(photos: communityPhotos) }
        }
    }

    private func loadImage(_ photo: DogPark.Photo) -> UIImage? {
        guard let file = Bundle.main.url(forResource: photo.fileName, withExtension: nil) else { return nil }
        return UIImage(contentsOfFile: file.path)
    }
}

private struct DogParkIllustration: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(TrailColor.moss)
            Canvas { context, canvas in
                let scale = min(canvas.width / 310, canvas.height / 160)
                let offset = CGPoint(x: (canvas.width - 310 * scale) / 2, y: (canvas.height - 160 * scale) / 2)
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: offset.x + x * scale, y: offset.y + y * scale)
                }
                var fence = Path()
                for x in stride(from: CGFloat(32), through: 278, by: 27) {
                    fence.move(to: point(x, 113))
                    fence.addLine(to: point(x, 84))
                    fence.addLine(to: point(x + 4, 79))
                    fence.addLine(to: point(x + 8, 84))
                    fence.addLine(to: point(x + 8, 113))
                }
                for height in [CGFloat(92), 105] {
                    fence.move(to: point(29, height))
                    fence.addLine(to: point(282, height))
                }
                context.stroke(fence, with: .color(TrailColor.pine.opacity(0.27)), style: .init(lineWidth: 1.4))
                var obstacles = Path()
                obstacles.move(to: point(26, 129))
                obstacles.addLine(to: point(284, 129))
                obstacles.move(to: point(48, 129))
                obstacles.addLine(to: point(87, 94))
                obstacles.addLine(to: point(128, 129))
                obstacles.move(to: point(64, 129))
                obstacles.addLine(to: point(87, 110))
                obstacles.addLine(to: point(111, 129))
                obstacles.move(to: point(199, 129))
                obstacles.addLine(to: point(199, 96))
                obstacles.addQuadCurve(to: point(251, 96), control: point(225, 59))
                obstacles.addLine(to: point(251, 129))
                obstacles.move(to: point(204, 106))
                obstacles.addLine(to: point(246, 106))
                context.stroke(obstacles, with: .color(TrailColor.pine), style: .init(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                context.draw(Text(Image(systemName: "pawprint")).font(.system(size: 49 * scale, weight: .medium))
                    .foregroundStyle(TrailColor.pine), at: point(150, 68))
            }
        }
        .accessibilityLabel(AppLanguage.text("Ilustracja wybiegu dla psów"))
    }
}
