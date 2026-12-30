import PhotosUI
import SwiftUI

struct CommunitySnapshot: Decodable {
    let count: Int
    let average: Double?
    let myStars: Int?
    let remaining: Int
    let entries: [CommunityPost]
}

struct CommunityPost: Decodable, Identifiable {
    let id: UUID
    let authorId: UUID
    let note: String
    let photos: [Data]
    let status: String
    let mine: Bool
    let createdAt: TimeInterval
}

struct CommunityView: View {
    @ObservedObject var store: WalkSharing
    let target: String
    var isPark = false
    var onPhotosChange: (([Data]) -> Void)? = nil
    @AppStorage("discoveryBlockedAuthors") private var blockedAuthors = ""
    @State private var editedPost: CommunityPost?
    @State private var snapshot: CommunitySnapshot?
    @State private var writing = false
    @State private var rating = false
    @State private var error: String?
    @State private var notice: String?

    private var isVeterinarian: Bool { target.hasPrefix("vet:") }
    private var usesReviews: Bool { isPark || isVeterinarian }

    private var blocked: [UUID] {
        blockedAuthors.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }

    private var visiblePosts: [CommunityPost] {
        (snapshot?.entries ?? []).filter { $0.mine || !blocked.contains($0.authorId) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(AppLanguage.text(isVeterinarian ? "Opinie o gabinecie" : isPark ? "Opinie o wybiegu" : "Komentarze do trasy"))
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let snapshot {
                ratingControls(snapshot)
                if visiblePosts.isEmpty {
                    Text(AppLanguage.text(usesReviews ? "Brak opinii" : "Brak komentarzy"))
                        .font(.subheadline)
                        .foregroundStyle(TrailColor.muted)
                }
                ForEach(visiblePosts) { post in postCard(post) }
                Button {
                    writing = true
                } label: {
                    Label(AppLanguage.text(usesReviews ? "Dodaj opinię" : "Dodaj komentarz"),
                          systemImage: snapshot.remaining > 0 ? "square.and.pencil" : "text.bubble")
                }
                .buttonStyle(TrailButton())
            } else if error == nil {
                ProgressView()
            } else {
                Button(AppLanguage.text("Ponów")) { Task { await reload() } }
                    .buttonStyle(.bordered)
            }
            if let notice { Text(notice).font(.footnote).foregroundStyle(TrailColor.muted) }
            if let error { Text(error).font(.footnote).foregroundStyle(TrailColor.rust) }
        }
        .task(id: target) { await reload() }
        .onChange(of: blockedAuthors) { _, _ in publishPhotos() }
        .sheet(isPresented: $writing, onDismiss: { Task { await reload() } }) {
            CommunityComposer(store: store, target: target, isPark: usesReviews, capacity: snapshot?.remaining ?? 0) {
                notice = AppLanguage.text("Wysłano do moderacji.")
            }
        }
        .confirmationDialog(AppLanguage.text("Usuń wpis"), isPresented: Binding(
            get: { editedPost != nil }, set: { if !$0 { editedPost = nil } }
        ), titleVisibility: .visible, presenting: editedPost) { post in
            Button(AppLanguage.text("Usuń wpis"), role: .destructive) {
                Task { await change("community_remove", ["p_id": post.id.uuidString]) }
            }
        }
    }

    private func ratingControls(_ snapshot: CommunitySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let average = snapshot.average {
                Label(AppLanguage.text("%@ na 5 · Oceny: %lld",
                                       average.formatted(.number.precision(.fractionLength(1)).locale(AppLanguage.locale)),
                                       snapshot.count), systemImage: "star.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(TrailColor.ink)
            }
            Text(AppLanguage.text("Twoja ocena")).font(.footnote).foregroundStyle(TrailColor.muted)
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { stars in
                    Button {
                        rating = true
                        Task {
                            await change("community_rate", ["p_target": target, "p_stars": stars])
                            rating = false
                        }
                    } label: {
                        Image(systemName: stars <= (snapshot.myStars ?? 0) ? "star.fill" : "star")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(TrailColor.rust)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(rating)
                    .accessibilityLabel(AppLanguage.text("Oceń na %lld z 5", stars))
                    .accessibilityAddTraits(stars == snapshot.myStars ? .isSelected : [])
                }
            }
        }
    }

    private func postCard(_ post: CommunityPost) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(AppLanguage.text(post.mine ? "Ty" : "Opiekun"), systemImage: "person.crop.circle")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if post.status == "pending" {
                    Text(AppLanguage.text("W moderacji")).font(.caption).foregroundStyle(TrailColor.rust)
                }
                Menu {
                    if post.mine {
                        Button(AppLanguage.text("Usuń wpis"), systemImage: "trash", role: .destructive) {
                            editedPost = post
                        }
                    } else {
                        Button(AppLanguage.text("Zgłoś wpis"), systemImage: "flag") {
                            Task {
                                await change("community_report", ["p_id": post.id.uuidString],
                                             success: AppLanguage.text("Zgłoszenie wysłane."))
                            }
                        }
                        Button(AppLanguage.text("Ukryj treści autora"), systemImage: "eye.slash", role: .destructive) {
                            blockedAuthors = (blocked.filter { $0 != post.authorId } + [post.authorId])
                                .suffix(300).map(\.uuidString).joined(separator: ",")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(AppLanguage.text("Opcje wpisu"))
                }
            }
            if !post.note.isEmpty { Text(post.note) }
            if !post.photos.isEmpty { CommunityPhotos(photos: post.photos) }
            Text(Date(timeIntervalSince1970: post.createdAt).formatted(.dateTime.day().month().year()))
                .font(.caption).foregroundStyle(TrailColor.muted)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(TrailColor.border) }
    }

    private func reload() async {
        error = nil
        do {
            snapshot = try await store.discover("community", ["p_target": target])
            publishPhotos()
        } catch {
            if !Task.isCancelled { self.error = AppLanguage.text("Nie udało się odczytać opinii.") }
        }
    }

    private func publishPhotos() {
        onPhotosChange?(visiblePosts.filter { $0.status == "published" }.flatMap(\.photos))
    }

    private func change(_ operation: String, _ arguments: [String: Any], success: String? = nil) async {
        do {
            try await store.changeDiscovery(operation, arguments)
            await reload()
            if let success { notice = success }
        } catch { self.error = AppLanguage.text("Nie udało się zapisać zmiany.") }
    }
}

private struct CommunityComposer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: WalkSharing
    let target: String
    let isPark: Bool
    let capacity: Int
    let submitted: () -> Void
    @State private var draftID = UUID()
    @State private var note = ""
    @State private var selections: [PhotosPickerItem] = []
    @State private var photos: [Data] = []
    @State private var preparing = false
    @State private var busy = false
    @State private var error: String?

    private var canSend: Bool {
        !busy && !preparing && photos.count == selections.count && note.count <= 1200
            && (!note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(AppLanguage.text(isPark ? "Twoja opinia" : "Twój komentarz"), text: $note, axis: .vertical)
                        .lineLimit(4...9)
                    if capacity > 0 {
                        PhotosPicker(selection: $selections, maxSelectionCount: capacity, matching: .images) {
                            Label(AppLanguage.text("Dodaj zdjęcia · dostępne miejsca: %lld", capacity),
                                  systemImage: "photo.on.rectangle")
                        }
                    }
                    if !photos.isEmpty { CommunityPhotos(photos: photos) }
                } footer: {
                    Text(AppLanguage.text("Treść i zdjęcia pojawią się po zatwierdzeniu przez moderatora."))
                }
                if preparing || busy { ProgressView() }
                if let error { Text(error).font(.footnote).foregroundStyle(TrailColor.rust) }
                Button(AppLanguage.text("Wyślij do moderacji")) { Task { await send() } }
                    .buttonStyle(TrailButton())
                    .disabled(!canSend)
                    .opacity(canSend ? 1 : 0.55)
                    .listRowBackground(Color.clear)
            }
            .navigationTitle(AppLanguage.text(isPark ? "Dodaj opinię" : "Dodaj komentarz"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Anuluj")) { dismiss() }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
            .task(id: selections) { await preparePhotos() }
        }
    }

    private func preparePhotos() async {
        let items = selections
        preparing = true
        error = nil
        var prepared: [Data] = []
        for item in items {
            guard !Task.isCancelled else { return }
            if let original = try? await item.loadTransferable(type: Data.self),
               let photo = await Task.detached(operation: { DiscoveryPhotoEncoding.jpeg(original) }).value {
                prepared.append(photo)
            }
        }
        guard !Task.isCancelled else { return }
        photos = prepared
        preparing = false
        if photos.count != items.count {
            error = AppLanguage.text("Nie udało się przygotować zdjęcia. Wybierz inne.")
        }
    }

    private func send() async {
        guard canSend else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.changeDiscovery("community_post", [
                "p_id": draftID.uuidString, "p_target": target, "p_note": note,
                "p_photos": photos.map { $0.base64EncodedString() }
            ])
            submitted()
            dismiss()
        } catch {
            self.error = AppLanguage.text("Nie udało się wysłać wpisu. Sprawdź dostępne miejsca na zdjęcia.")
        }
    }
}

struct CommunityPhotos: View {
    let photos: [Data]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(photos.indices, id: \.self) { index in
                    if let image = UIImage(data: photos[index]) {
                        Image(uiImage: image)
                            .resizable().scaledToFill()
                            .frame(width: 170, height: 125)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel(AppLanguage.text("Zdjęcie dodane przez opiekuna"))
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

struct CommunityModerationView: View {
    private struct Entry: Decodable, Identifiable {
        let id: UUID
        let target: String
        let note: String
        let photoCount: Int
        let reports: Int

        var park: DogPark? {
            guard target.hasPrefix("park:") else { return nil }
            return DogPark.directory.first { $0.id == String(target.dropFirst(5)) }
        }

        var veterinarian: Veterinarian? {
            guard target.hasPrefix("vet:") else { return nil }
            return Veterinarian.directory.first { $0.id == String(target.dropFirst(4)) }
        }

        var routeID: UUID? {
            guard target.hasPrefix("walk:") else { return nil }
            return UUID(uuidString: String(target.dropFirst(5)))
        }
    }

    @ObservedObject var store: WalkSharing
    @State private var items: [Entry] = []
    @State private var loading = true
    @State private var deciding = false
    @State private var loadingPhotos: UUID?
    @State private var previews: [UUID: [Data]] = [:]
    @State private var error: String?
    @State private var notice: String?

    var body: some View {
        List {
            if let notice { Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(TrailColor.pine) }
            if let error { Text(error).foregroundStyle(TrailColor.rust) }
            if loading { ProgressView() }
            else if items.isEmpty && error == nil {
                ContentUnavailableView(AppLanguage.text("Brak wpisów do moderacji"), systemImage: "checkmark.bubble")
            }
            ForEach(items) { entry in
                Section {
                    if let name = entry.park?.name ?? entry.veterinarian?.name { Text(name).font(.headline) }
                    if let id = entry.routeID {
                        NavigationLink(AppLanguage.text("Podgląd trasy")) {
                            PublicWalkView(store: store, routeID: id, useAccount: true)
                        }
                    }
                    if !entry.note.isEmpty { Text(entry.note) }
                    if let photos = previews[entry.id] {
                        CommunityPhotos(photos: photos)
                    } else if entry.photoCount > 0 {
                        Button(AppLanguage.text("Pokaż zdjęcia (%lld)", entry.photoCount), systemImage: "photo") {
                            Task { await loadPhotos(entry) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(loadingPhotos != nil)
                        if loadingPhotos == entry.id { ProgressView() }
                    }
                    if entry.reports > 0 { Text(AppLanguage.text("Zgłoszenia: %lld", entry.reports)) }
                    HStack {
                        Button(AppLanguage.text("Zaakceptuj")) { Task { await review(entry, approved: true) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(entry.photoCount > 0 && previews[entry.id] == nil)
                        Button(AppLanguage.text("Usuń wpis"), role: .destructive) {
                            Task { await review(entry, approved: false) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .disabled(deciding)
                }
            }
        }
        .navigationTitle(AppLanguage.text("Moderacja opinii i zdjęć"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do { items = try await store.discover("community_queue") }
        catch { self.error = AppLanguage.text("Nie udało się odczytać kolejki moderacji.") }
    }

    private func loadPhotos(_ entry: Entry) async {
        guard loadingPhotos == nil else { return }
        loadingPhotos = entry.id
        defer { loadingPhotos = nil }
        do {
            previews[entry.id] = try await store.discover("community_review_photos", ["p_id": entry.id.uuidString])
        } catch { self.error = AppLanguage.text("Nie udało się odczytać zdjęć.") }
    }

    private func review(_ entry: Entry, approved: Bool) async {
        guard !deciding else { return }
        deciding = true
        defer { deciding = false }
        do {
            try await store.changeDiscovery("community_review", ["p_id": entry.id.uuidString, "p_approve": approved])
            previews.removeValue(forKey: entry.id)
            await load()
            notice = AppLanguage.text(approved ? "Wpis zaakceptowany." : "Wpis został usunięty.")
        } catch { self.error = AppLanguage.text("Nie udało się zapisać decyzji.") }
    }
}
