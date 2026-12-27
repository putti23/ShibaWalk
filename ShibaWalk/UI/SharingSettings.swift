import PhotosUI
import AuthenticationServices
import CoreImage.CIFilterBuiltins
import MapKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

struct SharingSettings: View {
    @ObservedObject var store: WalkSharing
    let settingUp: Bool
    let present: (SharingSheet) -> Void
    @State private var confirmsReviewSignOut = false

    var body: some View {
        Section {
            Toggle(AppLanguage.text("Współdzielenie spacerów"), isOn: Binding(
                get: { store.enabled || settingUp },
                set: { enabled in
                    if enabled && !store.enabled { present(.setup) }
                    if !enabled && store.enabled { store.pause() }
                }
            ))
            .accessibilityIdentifier("walk-sharing-toggle")
            .disabled(!store.available || store.busy)
            if !store.available {
                Text(AppLanguage.text("Współdzielenie jest niedostępne w tej wersji."))
                    .foregroundStyle(.secondary)
            }
            if store.enabled {
                LabeledContent(AppLanguage.text("Nazwa opiekuna"), value: store.name)
                if store.needsTermsUpdate {
                    Button(AppLanguage.text("Synchronizuj starsze spacery")) { present(.updateTerms) }
                        .disabled(store.busy)
                }
                Button(AppLanguage.text("Dołącz do grupy opiekuna")) { present(.scanner) }
                    .disabled(store.busy || !DataScannerViewController.isSupported)
                if let lastSync = store.lastSync {
                    LabeledContent(AppLanguage.text("Ostatnia synchronizacja"),
                                   value: lastSync.formatted(.dateTime.day().month().hour().minute()))
                }
            }
            if let error = store.error ?? store.syncError {
                Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
            }
            if store.isReviewAccount {
                Button(AppLanguage.text("Wyloguj z demo"), role: .destructive) { confirmsReviewSignOut = true }
                    .disabled(store.busy)
            } else if store.hasAccount {
                Button(AppLanguage.text("Usuń konto i dane z chmury"), role: .destructive) { present(.deleteAccount) }
                    .disabled(store.busy)
            }
            if store.busy { ProgressView() }
        } header: {
            Label(AppLanguage.text("Grupa opiekunów"), systemImage: "person.2")
        } footer: {
            Text(AppLanguage.text("Wyłączenie zatrzymuje synchronizację nowych spacerów. Już zapisane spacery możesz usunąć osobno lub usunąć konto i dane z chmury."))
        }
        .confirmationDialog(AppLanguage.text("Wyczyścić dane demo na tym iPhonie?"),
                            isPresented: $confirmsReviewSignOut, titleVisibility: .visible) {
            Button(AppLanguage.text("Wyloguj z demo"), role: .destructive) {
                Task { await store.resetLocalAccount() }
            }
        }
    }
}

enum SharingSheet: Identifiable {
    case setup
    case updateTerms
    case deleteAccount
    case scanner
    case invitation(String)

    var id: String {
        switch self {
        case .setup: "setup"
        case .updateTerms: "updateTerms"
        case .deleteAccount: "deleteAccount"
        case .scanner: "scanner"
        case .invitation: "invitation"
        }
    }

    var isSetup: Bool {
        if case .setup = self { return true }
        return false
    }
}

struct SharingSheetView: View {
    @ObservedObject var store: WalkSharing
    let sheet: SharingSheet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch sheet {
        case .setup, .updateTerms, .deleteAccount:
            SharingAuthorization(store: store, mode: sheet)
        case .scanner:
            NavigationStack {
                Group {
                    if DataScannerViewController.isAvailable {
                        SharingScanner { code in
                            dismiss()
                            Task { await store.join(code) }
                        } failure: {
                            store.report(AppLanguage.text("Zezwól na dostęp do aparatu, aby zeskanować kod QR."))
                            dismiss()
                        }
                    } else {
                        ContentUnavailableView(AppLanguage.text("Aparat niedostępny"), systemImage: "camera")
                    }
                }
                .navigationTitle(AppLanguage.text("Zeskanuj kod QR"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(AppLanguage.text("Anuluj")) { dismiss() }
                    }
                }
            }
        case .invitation(let code):
            SharingQRCode(code: code)
        }
    }
}

private struct SharingAuthorization: View {
    @ObservedObject var store: WalkSharing
    let mode: SharingSheet
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @FocusState private var editingName: Bool
    @State private var agreement = false
    @State private var nonce = ""
    @State private var error: String?

    init(store: WalkSharing, mode: SharingSheet) {
        self.store = store
        self.mode = mode
        _name = State(initialValue: store.name)
    }

    private var deleting: Bool {
        if case .deleteAccount = mode { return true }
        return false
    }

    private var updatingTerms: Bool {
        if case .updateTerms = mode { return true }
        return false
    }

    private var validName: Bool {
        (1...60).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    var body: some View {
        NavigationStack {
            Form {
                if deleting {
                    Text(AppLanguage.text("Potwierdź kontem Apple usunięcie profilu, treści i spacerów z ShibaWalk oraz zapisów z tego iPhone’a. Kopie w Stravie i Apple Fitness pozostaną dostępne."))
                } else {
                    Section {
                        if !updatingTerms {
                            TextField(AppLanguage.text("Nazwa opiekuna (wymagana)"), text: $name)
                                .textContentType(.nickname)
                                .focused($editingName)
                                .accessibilityIdentifier("sharing-caregiver-name")
                                .task {
                                    guard name.isEmpty else { return }
                                    do { try await Task.sleep(for: .milliseconds(300)) }
                                    catch { return }
                                    if name.isEmpty { editingName = true }
                                }
                        }
                        Toggle(AppLanguage.text("Czy zgadzasz się na warunki?"), isOn: $agreement)
                        NavigationLink(AppLanguage.text("Warunki i prywatność")) { SharingTermsView() }
                    }
                }
                if updatingTerms {
                    Button(AppLanguage.text("Synchronizuj")) {
                        Task {
                            await store.acceptUpdatedTerms()
                            if !store.needsTermsUpdate { dismiss() }
                        }
                    }
                    .disabled(store.busy || !agreement)
                } else if !deleting {
                    Button(AppLanguage.text("Włącz współdzielenie")) {
                        Task {
                            await store.enable(name: name)
                            if store.enabled { dismiss() }
                        }
                    }
                    .disabled(store.busy || !agreement || !validName)
                } else {
                    SignInWithAppleButton(.continue) { request in
                        nonce = SharingCrypto.randomBytes().map { String(format: "%02x", $0) }.joined()
                        request.nonce = SharingCrypto.digest(nonce)
                    } onCompletion: { result in
                        handle(result)
                    }
                    .frame(height: 48)
                    .disabled(store.busy)
                }
                if store.busy { ProgressView() }
                if let error = error ?? store.error {
                    Text(error).font(.footnote).foregroundStyle(TrailColor.rust)
                }
            }
            .navigationTitle(AppLanguage.text(deleting ? "Usuń konto" : "Współdzielenie spacerów"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Anuluj")) { dismiss() }.disabled(store.busy)
                }
            }
            .interactiveDismissDisabled(store.busy)
        }
    }

    private func handle(_ result: Result<ASAuthorization, Error>) {
        guard case let .success(authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.identityToken,
              let token = String(data: data, encoding: .utf8), !nonce.isEmpty else {
            if case let .failure(failure as ASAuthorizationError) = result, failure.code == .canceled { return }
            error = AppLanguage.text("Logowanie Apple nie powiodło się.")
            return
        }
        error = nil
        let nonce = nonce
        Task {
            guard let data = credential.authorizationCode, let code = String(data: data, encoding: .utf8) else {
                error = AppLanguage.text("Logowanie Apple nie powiodło się.")
                return
            }
            await store.deleteAccount(code: code, identityToken: token, nonce: nonce)
            if store.error == nil { dismiss() }
        }
    }
}

struct SharingTermsView: View {
    private var paragraphs: [String] {
        let language = AppLanguage.isPolish ? "pl" : "en"
        guard let url = Bundle.main.url(forResource: "sharing-terms." + language, withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(markdown.components(separatedBy: "\n\n").dropFirst())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(paragraphs, id: \.self) { paragraph in
                    if paragraph.hasPrefix("## ") {
                        Text(paragraph.dropFirst(3)).font(.headline).accessibilityAddTraits(.isHeader)
                    } else if let text = try? AttributedString(markdown: paragraph, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(text)
                    }
                }
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(AppLanguage.text("Warunki i prywatność"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SharingQRCode: View {
    let code: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let image = qrImage {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 280)
                        .padding(16)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel(AppLanguage.text("Kod zaproszenia"))
                }
                Text(AppLanguage.text("Pokaż kod wyłącznie osobie, którą zapraszasz. Kod jest jednorazowy i wygasa po 15 minutach."))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .navigationTitle(AppLanguage.text("Zaproś nowego opiekuna"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.text("Gotowe")) { dismiss() }
                }
            }
            .onChange(of: phase) { _, value in
                if value == .background { dismiss() }
            }
        }
    }

    private var qrImage: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct SharingScanner: UIViewControllerRepresentable {
    let scanned: (String) -> Void
    let failure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scanned: scanned, failure: failure) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                   qualityLevel: .balanced, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        do { try controller.startScanning() }
        catch { DispatchQueue.main.async { failure() } }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let scanned: (String) -> Void
        let failure: () -> Void
        private var finished = false

        init(scanned: @escaping (String) -> Void, failure: @escaping () -> Void) {
            self.scanned = scanned
            self.failure = failure
        }

        func dataScanner(_ controller: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !finished else { return }
            for case let .barcode(barcode) in addedItems {
                guard let code = barcode.payloadStringValue, code.hasPrefix("shibawalk-group:") else { continue }
                finished = true
                controller.stopScanning()
                scanned(code)
                return
            }
        }

        func dataScanner(_ controller: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            if !finished { failure() }
        }
    }
}

struct SharingAdminView: View {
    @ObservedObject var store: WalkSharing
    @State private var stats: SharingAdminStats?
    @State private var walks: [SharingAdminWalk] = []
    @State private var error: String?
    @State private var importing = false
    @State private var loading = false
    @State private var more = false
    @State private var route: Walk?

    var body: some View {
        List {
            if let stats {
                Section(AppLanguage.text("Statystyki wszystkich grup")) {
                    if let accounts = stats.accounts { statistic("Zarejestrowane konta", accounts) }
                    if let active = stats.activeAccounts { statistic("Konta aktywne w ostatnich 7 dniach", active) }
                    if let routes = stats.publicRoutes { statistic("Publiczne trasy", routes) }
                    statistic("Grupy", stats.groups)
                    statistic("Grupy aktywne w ostatnich 7 dniach", stats.activeGroups)
                    statistic("Grupy z co najmniej dwoma aktywnymi opiekunami", stats.sharedGroups)
                    statistic("Spacery", stats.walks)
                    statistic("Spacery w ostatnich 7 dniach", stats.recentWalks)
                    LabeledContent(AppLanguage.text("Dystans"), value: TrailFormat.kilometers(stats.distance) + " km")
                    LabeledContent(AppLanguage.text("Średni czas"), value: TrailFormat.duration(stats.averageElapsed))
                }
            }
            Section(AppLanguage.text("Klucz administracyjny")) {
                Button(AppLanguage.text("Wczytaj klucz z pliku")) { importing = true }
                Button(AppLanguage.text("Usuń klucz z tego iPhone’a"), role: .destructive) { store.removeAdminKey() }
            }
            Section(AppLanguage.text("Trasy spacerów")) {
                ForEach(walks) { walk in
                    Button {
                        Task {
                            do {
                                error = nil
                                route = try await store.adminRoute(walk)
                            } catch {
                                self.error = AppLanguage.text("Nie udało się otworzyć trasy. Sprawdź dostęp i klucz administracyjny.")
                            }
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            if let date = walk.uploaded { Text(date.formatted(.dateTime.day().month().year().hour().minute())) }
                            Text(TrailFormat.kilometers(walk.distanceMeters) + " km · " + TrailFormat.duration(walk.elapsedSeconds))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if more {
                    Button(AppLanguage.text("Wczytaj starsze")) { Task { await reload(append: true) } }
                        .disabled(loading)
                }
            }
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(TrailColor.rust) }
        }
        .navigationTitle(AppLanguage.text("Panel administracyjny"))
        .task { await reload() }
        .refreshable { await reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            do {
                let url = try result.get()
                let accessible = url.startAccessingSecurityScopedResource()
                defer { if accessible { url.stopAccessingSecurityScopedResource() } }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1024 else {
                    throw SharingError.missingKey
                }
                try store.loadAdminKey(String(contentsOf: url, encoding: .utf8))
                error = nil
            } catch {
                self.error = AppLanguage.text("Nie udało się wczytać klucza administracyjnego.")
            }
        }
        .sheet(item: $route) { walk in
            NavigationStack {
                LiveRouteMap(segments: walk.routeSegments, interaction: .all)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(walk.started.formatted(.dateTime.day().month().year().hour().minute()))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppLanguage.text("Gotowe")) { route = nil }
                        }
                    }
            }
        }
    }

    private func statistic(_ label: String, _ value: Int) -> some View {
        LabeledContent(AppLanguage.text(label), value: value.formatted())
    }

    private func reload(append: Bool = false) async {
        guard !loading else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            if !append { stats = try await store.adminStats() }
            let page = try await store.adminWalks(before: append ? walks.last : nil)
            walks = append ? walks + page : page
            more = page.count == 50
        } catch {
            self.error = AppLanguage.text("Nie udało się odczytać panelu administracyjnego.")
        }
    }
}


struct DogContextPicker: View {
    @ObservedObject var store: WalkSharing

    var body: some View {
        if store.selectableDogs.count > 1 {
            Menu {
                Picker(AppLanguage.text("Wybrany pies"), selection: Binding(
                    get: { store.selectedDog }, set: { if let id = $0 { store.choose(id) } }
                )) {
                    ForEach(store.selectableDogs) { dog in
                        Text(store.dogName(dog.id)).tag(Optional(dog.id))
                    }
                }
            } label: {
                Label(store.dogName(store.selectedDog), systemImage: "pawprint.fill")
                    .lineLimit(1)
            }
        }
    }
}

struct DogAvatar: View {
    let photo: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let photo, let image = UIImage(data: photo) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "pawprint.fill").font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(TrailColor.pine)
            }
        }
        .frame(width: size, height: size)
        .background(TrailColor.moss)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct DogProfileSheet: View {
    enum Mode: Hashable, Identifiable {
        case profile(UUID), add, directory
        var id: Self { self }
    }

    @ObservedObject var store: WalkSharing
    let mode: Mode
    @Environment(\.dismiss) private var dismiss
    @State private var sharingSheet: SharingSheet?

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .profile(let id):
                    if let dog = store.selectableDogs.first(where: { $0.id == id }) {
                        DogProfileEditor(store: store, dog: dog) { sharingSheet = $0 }
                    } else { directory }
                case .add:
                    DogProfileEditor(store: store) { sharingSheet = $0 }
                case .directory:
                    directory
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Zamknij")) { dismiss() }
                }
                if store.supportsMultipleDogProfiles {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { directory } label: { Text(AppLanguage.text("Psy")) }
                    }
                }
            }
        }
        .sheet(item: $sharingSheet) { SharingSheetView(store: store, sheet: $0) }
    }

    private var directory: some View {
        Form { DogProfilesSettings(store: store) { sharingSheet = $0 } }
            .navigationTitle(AppLanguage.text("Psy"))
    }
}

struct DogProfilesSettings: View {
    @ObservedObject var store: WalkSharing
    let present: (SharingSheet) -> Void

    var body: some View {
        Section(AppLanguage.text("Psy")) {
            if store.selectableDogs.isEmpty {
                Label(AppLanguage.text("Mój pies"), systemImage: "pawprint")
                Text(AppLanguage.text("Profil psa pojawi się po połączeniu z internetem."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(store.selectableDogs) { dog in
                NavigationLink {
                    DogProfileEditor(store: store, dog: dog, present: present)
                } label: {
                    HStack(spacing: 12) {
                        DogAvatar(photo: store.dogAvatar(dog.id), size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.dogName(dog.id))
                            Text(AppLanguage.text(dog.personal ? "Twój pies" : "Udostępniony pies"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .task(id: store.selectableDogs.prefix(3).map(\.id)) {
                let others = store.selectableDogs.prefix(3).map(\.id).filter { $0 != store.selectedDog }
                await store.loadDogAvatars(others)
            }
            if store.defaultDog != nil && store.supportsMultipleDogProfiles {
                NavigationLink {
                    DogProfileEditor(store: store, present: present)
                } label: {
                    Label(AppLanguage.text("Dodaj psa"), systemImage: "plus.circle")
                }
            }
        }
    }
}

private struct DogProfileEditor: View {
    @ObservedObject var store: WalkSharing
    var dog: SharingGroup?
    let present: (SharingSheet) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var profileName = ""
    @State private var description = ""
    @State private var photo: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var caregivers: [DogProfile.Caregiver] = []
    @State private var revoking: DogProfile.Caregiver?
    @State private var removingProfile = false
    @State private var ready = false
    @State private var failure: String?

    private var canEdit: Bool { dog?.personal ?? true }

    var body: some View {
        Form {
            if ready {
                Section {
                    DogAvatar(photo: photo, size: 118)
                        .overlay(alignment: .bottomTrailing) {
                            if canEdit {
                                PhotosPicker(selection: $photoItem, matching: .images) {
                                    Image(systemName: "pencil")
                                        .foregroundStyle(.white)
                                        .frame(width: 44, height: 44)
                                        .background(TrailColor.pine, in: Circle())
                                }
                                .accessibilityLabel(AppLanguage.text("Zmień zdjęcie psa"))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    if photo != nil, canEdit {
                        Button(AppLanguage.text("Usuń zdjęcie psa"), role: .destructive) {
                            photoItem = nil
                            photo = nil
                            loadingPhoto = false
                        }
                    }
                }
                if canEdit {
                    Section(AppLanguage.text("Dane psa")) {
                        TextField(AppLanguage.text("Imię psa"), text: $profileName)
                        TextField(AppLanguage.text("Opis psa"), text: $description, axis: .vertical)
                            .lineLimit(2...5)
                    }
                    Button(AppLanguage.text("Zapisz profil")) {
                        Task {
                            if await store.saveDog(dog?.id, profileName: profileName, description: description, photo: photo) {
                                dismiss()
                            }
                        }
                    }
                    .buttonStyle(TrailButton())
                    .disabled(store.busy || loadingPhoto || !(1...35).contains(profileName.trimmingCharacters(in: .whitespacesAndNewlines).count)
                              || description.count > 160)
                    if let dog {
                        if dog.archived == false {
                            Button(AppLanguage.text("Usuń profil psa"), role: .destructive) { removingProfile = true }
                                .disabled(store.busy || !store.canArchiveDog(dog))
                            if !store.canArchiveDog(dog) {
                                Text(AppLanguage.text("Dodaj drugiego psa, aby móc usunąć ten profil."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if !store.supportsMultipleDogProfiles {
                            Text(AppLanguage.text("Imię, opis i zdjęcie zapisują się na tym iPhonie."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section(AppLanguage.text("Opiekunowie")) {
                            if store.supportsMultipleDogProfiles {
                                if caregivers.isEmpty { Text(AppLanguage.text("Tylko Ty")) }
                                ForEach(caregivers) { caregiver in
                                    LabeledContent(caregiver.name) {
                                        Button(AppLanguage.text("Cofnij dostęp"), role: .destructive) { revoking = caregiver }
                                    }
                                }
                            }
                            if store.enabled {
                                Button(AppLanguage.text("Zaproś nowego opiekuna")) {
                                    Task { if let code = await store.invite(for: dog.id) { present(.invitation(code)) } }
                                }
                                .disabled(store.busy)
                            } else {
                                Text(AppLanguage.text("Włącz współdzielenie spacerów, aby zaprosić opiekuna."))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if !description.isEmpty { Text(description) }
            } else if failure == nil { ProgressView() }
            else { Button(AppLanguage.text("Spróbuj ponownie")) { Task { await load() } } }
            if let message = failure ?? store.error { Text(message).font(.footnote).foregroundStyle(TrailColor.rust) }
        }
        .navigationTitle(dog.map { store.dogName($0.id) } ?? AppLanguage.text("Dodaj psa"))
        .task(id: dog?.id) { await load() }
        .task(id: photoItem) {
            guard let item = photoItem else { return }
            loadingPhoto = true
            defer { if photoItem == item { loadingPhoto = false } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let jpeg = DiscoveryPhotoEncoding.jpeg(data) else {
                    if photoItem == item { failure = AppLanguage.text("Nie udało się przygotować zdjęcia psa.") }
                    return
                }
                guard !Task.isCancelled, photoItem == item else { return }
                photo = jpeg
                failure = nil
            } catch {
                if !Task.isCancelled && photoItem == item { failure = AppLanguage.text("Nie udało się przygotować zdjęcia psa.") }
            }
        }
        .confirmationDialog(AppLanguage.text("Usunąć profil psa?"), isPresented: $removingProfile, titleVisibility: .visible) {
            Button(AppLanguage.text("Usuń profil psa"), role: .destructive) {
                guard let dog else { return }
                Task {
                    if await store.archiveDog(dog.id) {
                        dismiss()
                    }
                }
            }
        } message: {
            Text(AppLanguage.text("Pies zniknie z wyboru profili. Dotychczasowe spacery pozostaną w historii."))
        }
        .confirmationDialog(AppLanguage.text("Cofnąć dostęp do profilu i spacerów psa?"),
                            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible, presenting: revoking) { caregiver in
            Button(AppLanguage.text("Cofnij dostęp"), role: .destructive) {
                guard let dog else { return }
                Task {
                    if await store.removeCaregiver(caregiver.id, from: dog.id) {
                        caregivers.removeAll { $0.id == caregiver.id }
                    }
                }
            }
        }
    }

    private func load() async {
        failure = nil
        guard let dog else { ready = true; return }
        do {
            let profile = try await store.dogProfile(dog.id)
            profileName = profile.name ?? dog.label
            description = profile.description
            photo = profile.photo
            caregivers = profile.caregivers
            ready = true
        } catch { failure = AppLanguage.text("Nie udało się pobrać profilu psa.") }
    }
}
