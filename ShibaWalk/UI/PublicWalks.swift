import ImageIO
import MapKit
import PhotosUI
import SwiftUI

struct PublishWalkView: View {
    @ObservedObject var store: WalkSharing
    let walk: Walk

    @State private var description = ""
    @State private var selections: [PhotosPickerItem] = []
    @State private var photos: [Data] = []
    @State private var publication: OwnedPublication?
    @State private var loading = true
    @State private var busy = false
    @State private var confirmsPublish = false
    @State private var confirmsRemove = false
    @State private var failure: String?
    @State private var photoError = false

    private var segments: [[[Double]]] { RoutePublication.geometry(from: walk) }
    private var canPublish: Bool { !busy && !segments.isEmpty && description.count <= 1200 && selections.count == photos.count }

    var body: some View {
        Form {
            if loading {
                ProgressView()
            } else if let publication {
                LabeledContent(AppLanguage.text("Status"), value: publication.status.label)
                NavigationLink(AppLanguage.text("Podgląd trasy")) {
                    PublicWalkView(store: store, routeID: publication.id, useAccount: true)
                }
                Button(AppLanguage.text("Usuń publiczną trasę"), role: .destructive) { confirmsRemove = true }
                    .disabled(busy)
            } else {
                Section {
                    TextField(AppLanguage.text("Opis spaceru"), text: $description, axis: .vertical)
                        .lineLimit(4...8)
                    PhotosPicker(selection: $selections, maxSelectionCount: 2, matching: .images, photoLibrary: .shared()) {
                        Label(AppLanguage.text("Dodaj maksymalnie 2 zdjęcia"), systemImage: "photo.on.rectangle")
                    }
                    if !photos.isEmpty { DiscoveryPhotos(photos: photos) }
                    if photoError { Text(AppLanguage.text("Nie udało się przygotować zdjęcia. Wybierz inne.")).foregroundStyle(.secondary) }
                }
                Button {
                    confirmsPublish = true
                } label: {
                    Label(AppLanguage.text("Publikuj trasę"), systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(TrailButton())
                .disabled(!canPublish)
                .opacity(canPublish ? 1 : 0.45)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("submit-public-route")
            }
            if busy { ProgressView() }
            if let failure { Text(failure).foregroundStyle(TrailColor.rust) }
            NavigationLink(AppLanguage.text("Warunki i prywatność")) { SharingTermsView() }
        }
        .navigationTitle(AppLanguage.text("Publikacja trasy"))
        .task { await load() }
        .task(id: selections) { await preparePhotos() }
        .confirmationDialog(AppLanguage.text("Pokazać trasę publicznie?"), isPresented: $confirmsPublish, titleVisibility: .visible) {
            Button(AppLanguage.text("Wyślij do publikacji")) { Task { await publish() } }
        } message: {
            Text(AppLanguage.text("Po moderacji inni zobaczą pełny przebieg, punkt startu, opis i wybrane zdjęcia. Sprawdź, czy możesz udostępnić te miejsca i zdjęcia."))
        }
        .confirmationDialog(AppLanguage.text("Usunąć publiczną trasę?"), isPresented: $confirmsRemove, titleVisibility: .visible) {
            Button(AppLanguage.text("Usuń publiczną trasę"), role: .destructive) { Task { await remove() } }
        }
    }

    private func load() async {
        defer { loading = false }
        do {
            let entries: [OwnedPublication] = try await store.discover("owned", ["p_walk": walk.id.uuidString], authenticated: true)
            publication = entries.first
        } catch { failure = AppLanguage.text("Nie udało się pobrać danych trasy.") }
    }

    private func preparePhotos() async {
        let items = selections
        photos = []
        photoError = false
        var prepared: [Data] = []
        for item in items {
            guard !Task.isCancelled else { return }
            do {
                guard let original = try await item.loadTransferable(type: Data.self),
                      let scaled = await Task.detached(operation: { DiscoveryPhotoEncoding.jpeg(original) }).value else {
                    if !Task.isCancelled { photoError = true }
                    continue
                }
                prepared.append(scaled)
            } catch {
                if !Task.isCancelled { photoError = true }
            }
        }
        if !Task.isCancelled { photos = prepared }
    }

    private func publish() async {
        guard !busy, photos.count == selections.count, !segments.isEmpty else { return }
        busy = true
        failure = nil
        defer { busy = false }
        let note = description.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let _: UUID = try await store.discover("submit", [
                "p_walk": walk.id.uuidString,
                "p_ended": walk.ended.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true)),
                "p_description": note.isEmpty ? walk.kind.title : note,
                "p_distance": max(1, min(1_000_000, Int(walk.distance.rounded()))),
                "p_segments": segments,
                "p_photos": photos.map { $0.base64EncodedString() }
            ], authenticated: true)
            await load()
        } catch { failure = AppLanguage.text("Nie udało się wysłać trasy do publikacji.") }
    }

    private func remove() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await store.changeDiscovery("remove", ["p_walk": walk.id.uuidString])
            publication = nil
        } catch { failure = AppLanguage.text("Nie udało się usunąć publicznej trasy.") }
    }
}

enum DiscoveryPhotoEncoding {
    nonisolated static func jpeg(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_280
        ]
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: small)
        for quality: CGFloat in [0.72, 0.55, 0.38, 0.22, 0.10] {
            if let jpeg = image.jpegData(compressionQuality: quality), jpeg.count <= 1_000_000 { return jpeg }
        }
        return nil
    }
}

struct DiscoveryPhotos: View {
    let photos: [Data]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(photos.indices, id: \.self) { index in
                if let image = UIImage(data: photos[index]) {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 130)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(AppLanguage.text("Zdjęcie trasy"))
                }
            }
        }
    }
}

struct PublicWalkView: View {
    @ObservedObject var store: WalkSharing
    let routeID: UUID
    var useAccount = false
    var block: ((UUID) -> Void)? = nil

    @State private var detail: PublicWalkDetail?
    @State private var failure: String?
    @State private var showsReport = false
    @State private var reported = false

    var body: some View {
        ScrollView {
            if let detail {
                VStack(alignment: .leading, spacing: 16) {
                    if let first = detail.mapSegments.first?.first {
                        Map {
                            ForEach(detail.mapSegments.indices, id: \.self) { index in
                                MapPolyline(coordinates: detail.mapSegments[index]).stroke(TrailColor.pine, lineWidth: 4)
                            }
                            Marker(AppLanguage.text("Start"), systemImage: "flag", coordinate: first)
                        }
                        .frame(height: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        Button(AppLanguage.text("Prowadź do startu")) {
                            MKMapItem(placemark: MKPlacemark(coordinate: first)).openInMaps()
                        }
                    }
                    Label(TrailFormat.kilometers(detail.distanceMeters) + " km", systemImage: "figure.walk")
                    Text(detail.description)
                    if !detail.photos.isEmpty { DiscoveryPhotos(photos: detail.photos) }
                    if !useAccount {
                        Divider()
                        CommunityView(store: store, target: "walk:" + routeID.uuidString.lowercased())
                    }
                    if let block {
                        if !reported {
                            Button(AppLanguage.text("Zgłoś trasę")) { showsReport = true }
                        }
                        if reported { Text(AppLanguage.text("Zgłoszenie wysłane.")).foregroundStyle(.secondary) }
                        Button(AppLanguage.text("Ukryj trasy tego autora"), role: .destructive) { block(detail.authorId) }
                        Link(AppLanguage.text("Kontakt i zgłoszenia"), destination: URL(string: "https://github.com/putti23/ShibaWalk/issues")!)
                    }
                    if let failure { Text(failure).foregroundStyle(TrailColor.rust) }
                }
                .padding(18)
            } else if let failure {
                ContentUnavailableView(failure, systemImage: "map")
            } else { ProgressView().padding() }
        }
        .navigationTitle(detail?.title ?? AppLanguage.text("Trasa spaceru"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: routeID) {
            do {
                let rows: [PublicWalkDetail] = try await store.discover("detail", ["p_id": routeID.uuidString],
                                                                        preferAccount: useAccount)
                detail = rows.first
                if detail == nil { failure = AppLanguage.text("Trasa jest niedostępna.") }
            } catch { failure = AppLanguage.text("Nie udało się pobrać danych trasy.") }
        }
        .confirmationDialog(AppLanguage.text("Zgłoś trasę"), isPresented: $showsReport, titleVisibility: .visible) {
            Button(AppLanguage.text("Ujawnia prywatne miejsce")) { report("privacy") }
            Button(AppLanguage.text("Nieodpowiednie treści")) { report("abuse") }
            Button(AppLanguage.text("Nieprawidłowa trasa")) { report("inaccurate") }
        }
    }

    private func report(_ code: String) {
        Task {
            do {
                try await store.changeDiscovery("report", ["p_id": routeID.uuidString, "p_reason": code])
                reported = true
            } catch { failure = AppLanguage.text("Nie udało się wysłać zgłoszenia.") }
        }
    }
}

struct PublishedWalkManager: View {
    @ObservedObject var store: WalkSharing
    @State private var entries: [ManagedPublication] = []
    @State private var removing: ManagedPublication?
    @State private var failure: String?

    var body: some View {
        List {
            ForEach(entries) { entry in
                NavigationLink {
                    PublicWalkView(store: store, routeID: entry.id, useAccount: true)
                } label: {
                    LabeledContent(RoutePublication.title(for: entry.description), value: entry.status.label)
                }
                .swipeActions {
                    Button(role: .destructive) { removing = entry } label: {
                        Label(AppLanguage.text("Usuń"), systemImage: "trash")
                    }
                }
            }
            if let failure { Text(failure).foregroundStyle(TrailColor.rust) }
        }
        .navigationTitle(AppLanguage.text("Moje publikacje"))
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(AppLanguage.text("Usunąć publiczną trasę?"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { entry in
            Button(AppLanguage.text("Usuń publiczną trasę"), role: .destructive) {
                Task {
                    do {
                        try await store.changeDiscovery("remove", ["p_walk": entry.localWalk.uuidString])
                        await load()
                    } catch { failure = AppLanguage.text("Nie udało się usunąć publicznej trasy.") }
                }
            }
        }
    }

    private func load() async {
        do { entries = try await store.discover("mine", authenticated: true) }
        catch { failure = AppLanguage.text("Nie udało się pobrać danych trasy.") }
    }
}

struct PublicRouteReviewQueue: View {
    @ObservedObject var store: WalkSharing
    @State private var entries: [ReviewPublication] = []
    @State private var failure: String?
    @State private var hasLoaded = false
    @State private var busy = false
    @State private var confirmation: String?

    private var showsConfirmation: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    var body: some View {
        List {
            ForEach(entries) { entry in
                Section {
                    NavigationLink(RoutePublication.title(for: entry.description)) {
                        PublicWalkView(store: store, routeID: entry.id, useAccount: true)
                    }
                    if entry.status == .pending {
                        Button(AppLanguage.text("Zatwierdź publikację")) { Task { await decide(entry, approve: true) } }
                            .disabled(busy)
                    }
                    Button(AppLanguage.text("Odrzuć trasę"), role: .destructive) { Task { await decide(entry, approve: false) } }
                        .disabled(busy)
                } header: {
                    Text(entry.reports > 0 ? AppLanguage.text("Zgłoszenia: %lld", entry.reports) : entry.status.label)
                }
            }
            if !entries.isEmpty, let failure { Text(failure).foregroundStyle(TrailColor.rust) }
        }
        .overlay {
            if entries.isEmpty {
                if let failure {
                    ContentUnavailableView {
                        Label(failure, systemImage: "exclamationmark.circle")
                    } actions: {
                        Button(AppLanguage.text("Ponów")) { Task { await refresh() } }
                            .disabled(busy)
                    }
                } else if hasLoaded {
                    ContentUnavailableView(AppLanguage.text("Brak tras do zaakceptowania"), systemImage: "checkmark.circle")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(AppLanguage.text("Moderacja tras"))
        .task { await refresh() }
        .refreshable { await refresh() }
        .alert(confirmation ?? "", isPresented: showsConfirmation) {
            Button("OK", role: .cancel) {}
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await load()
    }

    private func load() async {
        do {
            entries = try await store.discover("review_queue", authenticated: true)
            hasLoaded = true
            failure = nil
        } catch {
            if !Task.isCancelled { failure = AppLanguage.text("Nie udało się pobrać danych trasy.") }
        }
    }

    private func decide(_ entry: ReviewPublication, approve: Bool) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            try await store.changeDiscovery("review", ["p_id": entry.id.uuidString, "p_approve": approve])
            entries.removeAll { $0.id == entry.id }
            confirmation = AppLanguage.text(approve ? "Trasa została opublikowana" : "Trasa została odrzucona")
            await load()
        } catch {
            failure = AppLanguage.text("Nie udało się zapisać decyzji.")
        }
    }
}
