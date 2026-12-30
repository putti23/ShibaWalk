import CoreLocation
import MapKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: WalkModel
    @State private var sheet: Sheet?
    @State private var confirmsErasure = false
    @State private var erasureMessage: String?
    @State private var confirmsLegacyStravaResume = false
    @State private var stravaAuthorizationError: String?

    private enum Sheet: Identifiable {
        case home
        case sharing(SharingSheet)

        var id: String {
            switch self {
            case .home: "home"
            case .sharing(let sheet): sheet.id
            }
        }

        var settingUpSharing: Bool {
            if case .sharing(.setup) = self { return true }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                DogProfilesSettings(store: model.sharing) { sheet = .sharing($0) }
                startSettings
                stopSettings
                permissions
                synchronization
                SharingSettings(store: model.sharing, settingUp: sheet?.settingUpSharing == true) { sharingSheet in
                    model.sharing.report(nil)
                    sheet = .sharing(sharingSheet)
                }
                accountSettings
                diagnostics
                about
            }
            .scrollContentBackground(.hidden)
            .background(TrailColor.canvas)
            .navigationTitle(AppLanguage.text("Ustawienia"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .home:
                LocationPicker(point: model.settings.home, location: model.lastLocation,
                               radius: model.settings.homeRadius, title: AppLanguage.text("Punkt domu")) { point, _, _ in
                    model.updateSettings { $0.home = point }
                }
            case .sharing(let sharingSheet):
                SharingSheetView(store: model.sharing, sheet: sharingSheet)
            }
        }
        .confirmationDialog(AppLanguage.text("Usunąć wszystkie Twoje aktywności?"),
                            isPresented: $confirmsErasure, titleVisibility: .visible) {
            Button(AppLanguage.text("Usuń wszystkie moje aktywności"), role: .destructive) {
                Task {
                    let removed = await model.sharing.eraseActivities()
                    erasureMessage = AppLanguage.text(removed ? "Twoje aktywności zostały usunięte z ShibaWalk."
                                                     : "Nie udało się zakończyć usuwania. Spróbuj ponownie.")
                }
            }
        } message: {
            Text(AppLanguage.text("Usuniesz własne zakończone spacery z ShibaWalk, publiczne trasy, opinie, zdjęcia i oceny. Konto oraz kopie w Stravie i Apple Fitness zostaną zachowane."))
        }
        .alert(AppLanguage.text("Usuwanie aktywności"), isPresented: Binding(
            get: { erasureMessage != nil }, set: { if !$0 { erasureMessage = nil } }
        )) {
            Button("OK", role: .cancel) { erasureMessage = nil }
        } message: {
            Text(erasureMessage ?? "")
        }
        .tint(TrailColor.pine)
    }

    private var accountSettings: some View {
        Section(AppLanguage.text("Konto")) {
            NavigationLink(AppLanguage.text("Moje publikacje")) { PublishedWalkManager(store: model.sharing) }
            NavigationLink(AppLanguage.text("Regulamin i prywatność")) { SharingTermsView() }
            if model.sharing.isAdmin {
                NavigationLink(AppLanguage.text("Panel administracyjny")) { SharingAdminView(store: model.sharing) }
                NavigationLink(AppLanguage.text("Moderacja tras")) { PublicRouteReviewQueue(store: model.sharing) }
                NavigationLink(AppLanguage.text("Moderacja opinii i zdjęć")) { CommunityModerationView(store: model.sharing) }
            }
            Button(AppLanguage.text("Usuń wszystkie moje aktywności"), role: .destructive) { confirmsErasure = true }
                .disabled(model.sharing.busy || !model.syncing.isEmpty || !model.fitnessSyncing.isEmpty)
        }
    }

    private var startSettings: some View {
        Section {
            Toggle(AppLanguage.text("Włącz autostart"), isOn: setting(\.autoStart))
            if model.settings.autoStart {
                if model.sharing.selectableDogs.count > 1 || !model.sharing.hasAutoStartDog {
                    Picker(AppLanguage.text("Pies przypisany do autostartu"), selection: Binding(
                        get: { model.sharing.autoStartDog }, set: { model.sharing.chooseAutoStartDog($0) }
                    )) {
                        if !model.sharing.hasAutoStartDog {
                            Text(AppLanguage.text("Wybierz psa")).tag(nil as UUID?)
                        }
                        ForEach(model.sharing.selectableDogs) { dog in
                            Text(model.sharing.dogName(dog.id)).tag(Optional(dog.id))
                        }
                    }
                }
                Stepper(AppLanguage.text("Kroki do startu: %lld", Int(model.settings.startSteps)), value: setting(\.startSteps), in: 1...2_000)
                Stepper(AppLanguage.text("Okno startu: %lld min", Int(model.settings.startMinutes)), value: setting(\.startMinutes), in: 1...20)
                NavigationLink {
                    ZonesView(model: model)
                } label: {
                    let count = model.settings.startZones?.count ?? 0
                    LabeledContent(AppLanguage.text("Strefy startu"), value: count == 0 ? AppLanguage.text("Wszędzie") : "\(count)")
                }
            }
        } header: {
            Label(AppLanguage.text("Automatyczny Start"), systemImage: "play.circle")
        } footer: {
            Text(AppLanguage.text("Po wyjściu z domu lub istotnej zmianie położenia iPhone może wybudzić aplikację, by sprawdziła kroki. Wi-Fi i strefa domu blokują autostart. Start ręczny działa zawsze."))
        }
    }

    private var stopSettings: some View {
        Section {
            Toggle(AppLanguage.text("Włącz automatyczne zakończenie"), isOn: setting(\.automaticEnd))
            if model.settings.automaticEnd {
                Toggle(AppLanguage.text("Zakończ po bezruchu"), isOn: setting(\.autoFinish))
                if model.settings.autoFinish {
                    Stepper(AppLanguage.text("Próg kroków: %lld", Int(model.settings.stopSteps)), value: setting(\.stopSteps), in: 1...2_000)
                    Stepper(AppLanguage.text("Okno bezruchu: %lld min", Int(model.settings.stopMinutes)), value: setting(\.stopMinutes), in: 1...30)
                }
                Toggle(AppLanguage.text("Zakończ po powrocie do domu"), isOn: setting(\.finishAtHome))
                Button {
                    sheet = .home
                } label: {
                    LabeledContent(AppLanguage.text("Punkt na mapie"), value: model.settings.home == nil ? AppLanguage.text("Wybierz") : AppLanguage.text("Ustawiony"))
                }
                Stepper(AppLanguage.text("Promień: %lld m", Int(model.settings.homeRadius)),
                        value: setting(\.homeRadius), in: 25...1_000, step: 25)
                if model.settings.home != nil {
                    Button(AppLanguage.text("Usuń punkt domu"), role: .destructive) {
                        model.updateSettings { $0.home = nil }
                    }
                }
                NavigationLink {
                    ZonesView(model: model, ending: true)
                } label: {
                    LabeledContent(AppLanguage.text("Strefy zakończenia"), value: String(model.settings.finishZones?.count ?? 0))
                }
            }
        } header: {
            Label(AppLanguage.text("Automatyczne zakończenie"), systemImage: "stop.circle")
        } footer: {
            Text(AppLanguage.text("Możesz zakończyć ręcznie w dowolnym momencie. Ręczne nagranie zakończy się automatycznie dopiero po co najmniej 10 minutach bez wliczania pauz."))
        }
    }

    private var diagnostics: some View {
        Section {
            NavigationLink(AppLanguage.text("Dziennik zdarzeń")) {
                List {
                    if model.events.isEmpty {
                        ContentUnavailableView(AppLanguage.text("Brak zdarzeń"), systemImage: "list.bullet")
                    }
                    ForEach(model.events) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(AppLanguage.event(entry.event))
                            Text(entry.date.formatted(.dateTime.day().month().year().hour().minute().second()))
                                .font(.footnote).foregroundStyle(TrailColor.muted)
                        }
                    }
                }
                .navigationTitle(AppLanguage.text("Dziennik zdarzeń"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var permissions: some View {
        Section {
            Button {
                model.requestLocation(always: true)
            } label: {
                LabeledContent(AppLanguage.text("Lokalizacja"), value: locationLabel)
            }
            Button {
                model.requestMotion()
            } label: {
                LabeledContent(AppLanguage.text("Ruch i sprawność"), value: motionLabel)
            }
            if model.settings.autoStart && model.backgroundRefreshLimited {
                Label(AppLanguage.text("Sprawdź odświeżanie w tle i tryb niskiego zużycia energii."),
                      systemImage: "exclamationmark.triangle")
                    .font(.footnote)
            }
            Button(AppLanguage.text("Otwórz ustawienia iPhone’a")) { model.openSystemSettings() }
        } header: {
            Label(AppLanguage.text("Uprawnienia"), systemImage: "hand.raised")
        } footer: {
            Text(AppLanguage.text("Autostart w tle potrzebuje dokładnej lokalizacji „Zawsze” i dostępu do ruchu. Gdy iOS uśpi aplikację, wykrycie kroków może poczekać na jej wznowienie."))
        }
    }

    private var synchronization: some View {
        Section(AppLanguage.text("Synchronizacja")) {
            Toggle(AppLanguage.text("Automatyczna synchronizacja ze Stravą"), isOn: setting(\.automaticStrava))
            if model.settings.automaticStrava {
                NavigationLink {
                    StravaSettings(model: model)
                } label: {
                    LabeledContent(AppLanguage.text("Konto Strava"), value: model.stravaConnected ? AppLanguage.text("Połączone") : AppLanguage.text("Niepołączone"))
                }
                Stepper(
                    value: Binding(get: { model.minimumUploadMinutes }, set: model.setMinimumUploadMinutes),
                    in: WalkModel.minimumUploadRange
                ) {
                    LabeledContent(AppLanguage.text("Minimalny czas"), value: "\(model.minimumUploadMinutes) min")
                }
                .accessibilityIdentifier("strava-minimum-duration")
                Toggle(AppLanguage.text("Nie informuj obserwujących"), isOn: Binding(
                    get: { model.stravaMuteFollowers }, set: model.setStravaMuteFollowers
                ))
                if model.stravaMuteFollowers {
                    Text(AppLanguage.text("ShibaWalk wycisza nowe spacery po zapisaniu ich w Stravie. Znikają z aktualności, a dostęp z profilu zależy od widoczności aktywności w Stravie."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.stravaMuteFollowers && model.stravaConnected && !model.stravaCanMute {
                    Button(AppLanguage.text("Zezwól Stravie na wyciszanie")) {
                        Task { stravaAuthorizationError = await model.authorizeStravaMuting() }
                    }
                    .disabled(model.changingStrava || !model.syncing.isEmpty)
                    if let stravaAuthorizationError {
                        Text(stravaAuthorizationError).font(.footnote).foregroundStyle(TrailColor.rust)
                    }
                }
                if model.holdsLegacyPrivateUploads {
                    Button(AppLanguage.text("Wznów wysyłkę do Stravy")) { confirmsLegacyStravaResume = true }
                        .confirmationDialog(AppLanguage.text("Wznowić wysyłkę do Stravy?"),
                                            isPresented: $confirmsLegacyStravaResume, titleVisibility: .visible) {
                            Button(AppLanguage.text("Wznów wysyłkę do Stravy")) { model.resumeLegacyStravaUploads() }
                            Button(AppLanguage.text("Anuluj"), role: .cancel) {}
                        } message: {
                            Text(AppLanguage.text("Spacery otrzymają widoczność ustawioną na Twoim koncie Strava."))
                        }
                }
                TextField(AppLanguage.text("Nazwa spaceru w Stravie"), text: stravaTitle(.walk), prompt: Text(ActivityKind.walk.defaultStravaTitle))
                    .accessibilityLabel(AppLanguage.text("Nazwa spaceru w Stravie"))
                TextField(AppLanguage.text("Nazwa wędrówki w Stravie"), text: stravaTitle(.hike), prompt: Text(ActivityKind.hike.defaultStravaTitle))
                    .accessibilityLabel(AppLanguage.text("Nazwa wędrówki w Stravie"))
            }
            appleFitnessControls
        }
    }

    private var about: some View {
        Section(AppLanguage.text("O aplikacji")) {
            LabeledContent(AppLanguage.text("Autor"), value: "Radoslaw Putek")
            LabeledContent(AppLanguage.text("Wersja"), value: installedVersion)
            NavigationLink(AppLanguage.text("Prywatność")) {
                List {
                    Section(AppLanguage.text("Na iPhonie")) {
                        Text(AppLanguage.text("ShibaWalk zapisuje trasy, ustawienia i do 100 ostatnich zdarzeń na urządzeniu. Krokomierz służy do wykrywania ruchu i zliczania kroków podczas nagrania. Położenie umożliwia zapis śladu GPS i sprawdzenie stref."))
                    }
                    Section("Strava") {
                        Text(AppLanguage.text("Po połączeniu konta kwalifikujące się aktywności trafiają do Stravy wraz z nazwą, typem, czasem i trasą. Dane logowania do Stravy są przechowywane w pęku kluczy iPhone’a."))
                    }
                    Section(AppLanguage.text("Współdzielenie spacerów")) {
                        NavigationLink(AppLanguage.text("Warunki i prywatność")) { SharingTermsView() }
                    }
                    Section("Apple Fitness") {
                        Text(AppLanguage.text("Po włączeniu eksportu własne nowe aktywności trafiają do aplikacji Zdrowie i są widoczne w Fitness. Dane odczytane ze Zdrowia do wykrywania duplikatów pozostają na iPhonie."))
                    }
                    Section(AppLanguage.text("Usuwanie danych")) {
                        Text(AppLanguage.text("Wpis z dziennika możesz usunąć w jego szczegółach. Odłączenie konta usuwa zapisane dane logowania do Stravy. Aktywności już wysłane możesz usunąć w Stravie."))
                    }
                }
                .navigationTitle(AppLanguage.text("Prywatność"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return version }
        return "\(version) (\(build))"
    }

    @ViewBuilder private var appleFitnessControls: some View {
        if model.hasAppleFitness {
            Toggle(AppLanguage.text("Zapisuj spacery w Apple Fitness"), isOn: Binding(
                get: { model.fitnessEnabled },
                set: { enabled in Task { await model.setFitnessEnabled(enabled) } }
            ))
            .disabled(model.changingFitness)
            if model.fitnessError && model.fitnessEnabled {
                Button(AppLanguage.text("Ponów zapis w Apple Fitness")) { model.exportFitnessQueue() }
            }
        } else {
            LabeledContent("Apple Fitness", value: AppLanguage.text("Wymaga HealthKit"))
        }
    }

    private var locationLabel: String {
        switch model.locationStatus {
        case .authorizedAlways: return model.preciseLocation ? AppLanguage.text("Zawsze") : AppLanguage.text("Przybliżona")
        case .authorizedWhenInUse: return AppLanguage.text("W czasie używania")
        case .denied, .restricted: return AppLanguage.text("Brak dostępu")
        default: return AppLanguage.text("Udziel dostępu")
        }
    }

    private var motionLabel: String {
        if !model.hasPedometer { return AppLanguage.text("Niedostępny") }
        switch model.motionStatus {
        case .authorized: return AppLanguage.text("Włączony")
        case .denied, .restricted: return AppLanguage.text("Brak dostępu")
        default: return AppLanguage.text("Udziel dostępu")
        }
    }

    private func stravaTitle(_ kind: ActivityKind) -> Binding<String> {
        let title = setting(kind == .walk ? \.walkStravaTitle : \.hikeStravaTitle)
        return Binding(get: { title.wrappedValue ?? "" }, set: { title.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func setting<Value>(_ key: WritableKeyPath<DetectionSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: key] },
                set: { value in model.updateSettings { $0[keyPath: key] = value } })
    }
}

struct StravaSettings: View {
    @ObservedObject var model: WalkModel
    @State private var clientID = ""
    @State private var secret = ""
    @State private var error: String?

    var body: some View {
        Form {
            if model.stravaConnected {
                Section {
                    Label(AppLanguage.text("Konto połączone"), systemImage: "checkmark.circle.fill")
                    Button(AppLanguage.text("Rozłącz konto"), role: .destructive) { model.disconnectStrava() }
                        .disabled(!model.syncing.isEmpty)
                } footer: {
                    Text(AppLanguage.text("Aktywności mają widoczność ustawioną na Twoim koncie Strava."))
                }
            } else {
                Section {
                    Link(destination: URL(string: "https://www.strava.com/settings/api")!) {
                        Label(AppLanguage.text("Otwórz panel API Strava"), systemImage: "arrow.up.right.square")
                    }
                    LabeledContent("Authorization Callback Domain") {
                        Text("localhost").font(.system(.subheadline, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } footer: {
                    Text(AppLanguage.text("Utwórz aplikację w panelu API swojego konta, ustaw domenę callbacku i skopiuj jej dane poniżej."))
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
                        else { Label(AppLanguage.text("Połącz ze Strava"), systemImage: "link") }
                    }
                    .disabled(clientID.isEmpty || secret.isEmpty || model.changingStrava)
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
                    }
                } footer: {
                    Text(AppLanguage.text("Client Secret i tokeny zapisują się w pęku kluczy tego iPhone’a."))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(TrailColor.canvas)
        .navigationTitle("Strava")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ZonesView: View {
    @ObservedObject var model: WalkModel
    @State private var selected: StartZone?
    @State private var addsZone = false

    var ending = false
    private var zoneSetting: WritableKeyPath<DetectionSettings, [StartZone]?> { ending ? \.finishZones : \.startZones }
    private var zones: [StartZone] { model.settings[keyPath: zoneSetting] ?? [] }
    private var editorTitle: String { AppLanguage.text(ending ? "Strefa zakończenia" : "Strefa startu") }

    var body: some View {
        List {
            if zones.isEmpty {
                ContentUnavailableView(AppLanguage.text(ending ? "Brak stref zakończenia" : "Autostart wszędzie"), systemImage: "map",
                                       description: Text(AppLanguage.text(ending ? "Dodaj obszar, aby kończyć spacer po wejściu do niego." : "Dodaj obszar, aby ograniczyć miejsce rozpoczęcia.")))
            }
            ForEach(zones) { zone in
                Button {
                    selected = zone
                } label: {
                    LabeledContent(zone.name, value: "\(zone.radius) m")
                }
                .foregroundStyle(TrailColor.ink)
            }
            .onDelete { offsets in
                var next = zones
                next.remove(atOffsets: offsets)
                model.updateSettings { $0[keyPath: zoneSetting] = next.isEmpty ? nil : next }
            }
        }
        .navigationTitle(AppLanguage.text(ending ? "Strefy zakończenia" : "Strefy startu"))
        .toolbar {
            Button(AppLanguage.text("Dodaj strefę"), systemImage: "plus") { addsZone = true }
        }
        .sheet(isPresented: $addsZone) {
            LocationPicker(point: nil, location: model.lastLocation, radius: 500, title: editorTitle,
                           name: AppLanguage.text("Strefa %lld", Int(zones.count + 1))) { point, radius, name in
                model.updateSettings {
                    $0[keyPath: zoneSetting] = ($0[keyPath: zoneSetting] ?? []) + [StartZone(name: name, center: point, radius: radius)]
                }
            }
        }
        .sheet(item: $selected) { zone in
            LocationPicker(point: zone.center, location: nil, radius: zone.radius, title: editorTitle,
                           name: zone.name) { point, radius, name in
                model.updateSettings {
                    guard let index = $0[keyPath: zoneSetting]?.firstIndex(where: { $0.id == zone.id }) else { return }
                    $0[keyPath: zoneSetting]?[index] = StartZone(id: zone.id, name: name, center: point, radius: radius)
                }
            }
        }
    }
}

private struct LocationPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition
    @State private var center: CLLocationCoordinate2D
    @State private var radius: Int
    @State private var name: String
    let title: String
    let editsZone: Bool
    let onSave: (Coordinate, Int, String) -> Void

    init(point: Coordinate?, location: CLLocation?, radius: Int, title: String, name: String? = nil,
         onSave: @escaping (Coordinate, Int, String) -> Void) {
        let start = point.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            ?? location?.coordinate
            ?? CLLocationCoordinate2D(latitude: 52.1, longitude: 19.4)
        let span = point == nil && location == nil ? 850_000 : max(1_200, Double(radius) * 3)
        _center = State(initialValue: start)
        _position = State(initialValue: .region(MKCoordinateRegion(
            center: start, latitudinalMeters: span, longitudinalMeters: span
        )))
        _radius = State(initialValue: radius)
        _name = State(initialValue: name ?? "")
        self.title = title
        editsZone = name != nil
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
                    if editsZone {
                        TextField(AppLanguage.text("Nazwa strefy"), text: $name)
                            .textFieldStyle(.roundedBorder)
                        Stepper(value: $radius, in: 25...10_000, step: 25) {
                            LabeledContent(AppLanguage.text("Promień"), value: "\(radius) m")
                        }
                    }
                    Text(AppLanguage.text("Przesuń mapę, aby ustawić środek pod znacznikiem."))
                        .font(.footnote)
                        .foregroundStyle(TrailColor.muted)
                        .multilineTextAlignment(.center)
                    Button(AppLanguage.text("Zapisz")) {
                        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(Coordinate(latitude: center.latitude, longitude: center.longitude),
                               radius, label.isEmpty ? AppLanguage.text("Strefa startu") : label)
                        dismiss()
                    }
                    .buttonStyle(TrailButton())
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(TrailColor.paper)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Anuluj")) { dismiss() }
                }
            }
        }
    }
}
