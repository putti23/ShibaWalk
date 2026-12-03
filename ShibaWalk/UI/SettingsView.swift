import CoreLocation
import MapKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: WalkModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsHomePicker = false

    var body: some View {
        NavigationStack {
            Form {
                startSettings
                stopSettings
                homeSettings
                permissions
                strava
                heartRate
                about
            }
            .scrollContentBackground(.hidden)
            .background(TrailColor.canvas)
            .navigationTitle("Ustawienia")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gotowe") { dismiss() }.fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showsHomePicker) {
                HomePicker(home: model.settings.home, location: model.lastLocation, radius: model.settings.homeRadius) { home in
                    model.updateSettings { $0.home = home }
                }
            }
        }
        .tint(TrailColor.pine)
    }

    private var startSettings: some View {
        Section {
            Toggle("Automatyczny start", isOn: setting(\.autoStart))
            Stepper("Kroki do startu: \(model.settings.startSteps)", value: setting(\.startSteps), in: 1...2_000)
            Stepper("Okno startu: \(model.settings.startMinutes) min", value: setting(\.startMinutes), in: 1...20)
        } header: {
            Label("Rozpoczęcie", systemImage: "play.circle")
        } footer: {
            Text("Kroki uruchamiają autostart. Ciągły zapis GPS działa podczas nagrywania. Typ aktywności wybierasz na ekranie głównym.")
        }
    }

    private var stopSettings: some View {
        Section {
            Toggle("Zakończ po bezruchu", isOn: setting(\.autoFinish))
            Stepper("Próg kroków: \(model.settings.stopSteps)", value: setting(\.stopSteps), in: 1...2_000)
            Stepper("Okno bezruchu: \(model.settings.stopMinutes) min", value: setting(\.stopMinutes), in: 1...30)
        } header: {
            Label("Zakończenie", systemImage: "stop.circle")
        } footer: {
            Text("Gdy w tym oknie będzie mniej kroków niż wskazany próg, koniec trasy zostanie cofnięty do ostatnich wykrytych kroków.")
        }
    }

    private var homeSettings: some View {
        Section {
            Toggle("Zakończ po powrocie do domu", isOn: setting(\.finishAtHome))
            Button {
                showsHomePicker = true
            } label: {
                LabeledContent("Punkt na mapie", value: model.settings.home == nil ? "Wybierz" : "Ustawiony")
            }
            Stepper("Promień: \(model.settings.homeRadius) m",
                    value: setting(\.homeRadius), in: 25...1_000, step: 25)
            if model.settings.home != nil {
                Button("Usuń punkt domu", role: .destructive) {
                    model.updateSettings { $0.home = nil }
                }
            }
        } header: {
            Label("Dom", systemImage: "house")
        } footer: {
            Text("W strefie domu autostart jest wstrzymany. Nadal możesz rozpocząć nagrywanie ręcznie. Zakończenie po powrocie ustawiasz osobno.")
        }
    }

    private var permissions: some View {
        Section {
            Button {
                model.requestLocation(always: true)
            } label: {
                LabeledContent("Lokalizacja", value: locationLabel)
            }
            Button {
                model.requestMotion()
            } label: {
                LabeledContent("Ruch i sprawność", value: motionLabel)
            }
            Button("Otwórz ustawienia iPhone’a") { model.openSystemSettings() }
        } header: {
            Label("Uprawnienia", systemImage: "hand.raised")
        } footer: {
            Text("Autostart w tle potrzebuje dokładnej lokalizacji „Zawsze” i dostępu do ruchu. Gdy iOS uśpi aplikację, wykrycie kroków może poczekać na jej wznowienie.")
        }
    }

    private var strava: some View {
        Section {
            NavigationLink {
                StravaSettings(model: model)
            } label: {
                LabeledContent("Konto", value: model.stravaConnected ? "Połączone" : "Niepołączone")
            }
            Stepper(
                value: Binding(get: { model.minimumUploadMinutes }, set: model.setMinimumUploadMinutes),
                in: WalkModel.minimumUploadRange
            ) {
                LabeledContent("Minimalny czas", value: "\(model.minimumUploadMinutes) min")
            }
            .accessibilityIdentifier("strava-minimum-duration")
        } header: {
            Label("Strava", systemImage: "arrow.triangle.2.circlepath")
        } footer: {
            Text("Próg dotyczy kolejnych zapisów. Ustaw 0 min, aby wyłączyć próg czasu.")
        }
    }

    private var about: some View {
        Section("O aplikacji") {
            LabeledContent("Autor", value: "Radoslaw Putek")
            LabeledContent("Wersja", value: installedVersion)
        }
    }

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return version }
        return "\(version) (\(build))"
    }

    private var heartRate: some View {
        Section {
            if model.hasHeartRate {
                Toggle("Dołącz tętno do wysyłki", isOn: Binding(
                    get: { model.settings.includeHeartRate },
                    set: { enabled in
                        if enabled { Task { await model.requestHeartRate() } }
                        else { model.updateSettings { $0.includeHeartRate = false } }
                    }
                ))
            } else {
                LabeledContent("Odczyt tętna", value: "Wymaga HealthKit")
            }
        } header: {
            Label("Zdrowie", systemImage: "heart")
        } footer: {
            Text(model.hasHeartRate
                 ? "Aktywność wyślemy z próbkami dostępnymi w Zdrowiu w momencie wysyłki."
                 : "Odczyt tętna jest dostępny w wariancie aplikacji z HealthKit.")
        }
    }

    private var locationLabel: String {
        switch model.locationStatus {
        case .authorizedAlways: return model.preciseLocation ? "Zawsze" : "Przybliżona"
        case .authorizedWhenInUse: return "W czasie używania"
        case .denied, .restricted: return "Brak dostępu"
        default: return "Udziel dostępu"
        }
    }

    private var motionLabel: String {
        if !model.hasPedometer { return "Niedostępny" }
        switch model.motionStatus {
        case .authorized: return "Włączony"
        case .denied, .restricted: return "Brak dostępu"
        default: return "Udziel dostępu"
        }
    }

    private func setting<Value>(_ key: WritableKeyPath<DetectionSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: key] },
                set: { value in model.updateSettings { $0[keyPath: key] = value } })
    }
}

private struct StravaSettings: View {
    @ObservedObject var model: WalkModel
    @State private var clientID = ""
    @State private var secret = ""
    @State private var error: String?

    var body: some View {
        Form {
            if model.stravaConnected {
                Section {
                    Label("Konto połączone", systemImage: "checkmark.circle.fill")
                    Button("Rozłącz konto", role: .destructive) { model.disconnectStrava() }
                        .disabled(!model.syncing.isEmpty)
                } footer: {
                    Text("Aktywności mają widoczność ustawioną na Twoim koncie Strava.")
                }
            } else {
                Section {
                    Link(destination: URL(string: "https://www.strava.com/settings/api")!) {
                        Label("Otwórz panel API Strava", systemImage: "arrow.up.right.square")
                    }
                    LabeledContent("Authorization Callback Domain") {
                        Text("localhost").font(.system(.subheadline, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } footer: {
                    Text("Utwórz aplikację w panelu API swojego konta, ustaw domenę callbacku i skopiuj jej dane poniżej.")
                }

                Section {
                    TextField("Client ID", text: $clientID)
                        .keyboardType(.numberPad)
                    SecureField("Client Secret", text: $secret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        error = nil
                        Task {
                            error = await model.connectStrava(clientID: clientID, clientSecret: secret)
                            if model.stravaConnected {
                                clientID = ""
                                secret = ""
                            }
                        }
                    } label: {
                        if model.changingStrava { ProgressView() }
                        else { Label("Połącz ze Strava", systemImage: "link") }
                    }
                    .disabled(clientID.isEmpty || secret.isEmpty || model.changingStrava)
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
                    }
                } footer: {
                    Text("Client Secret i tokeny zapisują się w pęku kluczy tego iPhone’a.")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(TrailColor.canvas)
        .navigationTitle("Strava")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct HomePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition
    @State private var center: CLLocationCoordinate2D
    let radius: Int
    let onSave: (Coordinate) -> Void

    init(home: Coordinate?, location: CLLocation?, radius: Int, onSave: @escaping (Coordinate) -> Void) {
        let start = home.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            ?? location?.coordinate
            ?? CLLocationCoordinate2D(latitude: 52.1, longitude: 19.4)
        let zoom = home != nil || location != nil
        _center = State(initialValue: start)
        _position = State(initialValue: .region(MKCoordinateRegion(
            center: start, latitudinalMeters: zoom ? 1_200 : 850_000,
            longitudinalMeters: zoom ? 1_200 : 850_000
        )))
        self.radius = radius
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Map(position: $position, interactionModes: [.pan, .zoom]) {
                UserAnnotation()
                MapCircle(center: center, radius: Double(radius))
                    .foregroundStyle(TrailColor.pine.opacity(0.17))
                    .stroke(TrailColor.pine.opacity(0.65), lineWidth: 1.5)
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControls { MapUserLocationButton() }
            .onMapCameraChange(frequency: .continuous) { center = $0.region.center }
            .overlay {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(TrailColor.pine, TrailColor.paper)
                    .shadow(color: .black.opacity(0.2), radius: 5, y: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Text("Przesuń mapę, aby ustawić dom pod znacznikiem.")
                        .font(.footnote)
                        .foregroundStyle(TrailColor.muted)
                        .multilineTextAlignment(.center)
                    Button("Zapisz punkt domu") {
                        onSave(Coordinate(latitude: center.latitude, longitude: center.longitude))
                        dismiss()
                    }
                    .buttonStyle(TrailButton())
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(TrailColor.paper)
            }
            .navigationTitle("Punkt domu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anuluj") { dismiss() }
                }
            }
        }
    }
}
