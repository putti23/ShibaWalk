import MapKit
import SwiftUI

struct ActivityDetail: View {
    @ObservedObject var model: WalkModel
    let identity: Walk.HistoryID
    private var walkID: UUID { identity.walk }
    private var activity: Walk? {
        model.walks.first { $0.historyID == identity } ??
            model.walks.first { identity.dog == nil && $0.id == walkID && model.sharing.isOwn($0) }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDeletion = false
    @State private var deletionError: String?
    @State private var exportError: String?
    @State private var showsMetricsEditor = false
    @State private var editedMetrics = false

    var body: some View {
        NavigationStack {
            if let walk = activity {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(walk)
                        let isOwn = model.sharing.isOwn(walk)
                        let isEditable = isOwn && model.isLocal(walk)
                        if isEditable { editAction(walk) }
                        if isOwn, walk.routeSegments.contains(where: { $0.count >= 2 }) {
                            NavigationLink {
                                PublishWalkView(store: model.sharing, walk: walk)
                            } label: {
                                Label(AppLanguage.text("Publikuj trasę"), systemImage: "globe.europe.africa")
                            }
                            .buttonStyle(TrailButton())
                            .accessibilityIdentifier("open-route-publisher")
                        }
                        if isEditable { exportActions(walk) }
                        route(walk)
                        if isOwn { deleteButton }
                    }
                    .padding(22)
                    .frame(maxWidth: 570)
                    .frame(maxWidth: .infinity)
                }
                .background(TrailColor.canvas.ignoresSafeArea())
                .foregroundStyle(TrailColor.ink)
                .navigationTitle(walk.kind.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(AppLanguage.text("Gotowe")) { dismiss() }
                    }
                }
            } else {
                ContentUnavailableView(AppLanguage.text("Spacer jest niedostępny."), systemImage: "figure.walk")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(AppLanguage.text("Gotowe")) { dismiss() }
                        }
                    }
            }
        }
        .sheet(isPresented: $showsMetricsEditor) {
            if let walk = activity {
                WalkMetricsEditor(walk: walk, hasSyncedMetrics: model.hasSyncedMetrics(walk)) { elapsed, distance in
                    if let error = model.editWalk(walk.id, elapsed: elapsed, distance: distance) { return error }
                    editedMetrics = true
                    return nil
                }
            }
        }
        .confirmationDialog(AppLanguage.text("Usunąć aktywność?"), isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button(AppLanguage.text("Usuń z dziennika"), role: .destructive) {
                if let error = model.deleteWalk(walkID) { deletionError = error }
                else { dismiss() }
            }
            Button(AppLanguage.text("Anuluj"), role: .cancel) {}
        } message: {
            let shared = activity?.sharingAssignment != nil
            Text(AppLanguage.text(shared ? "Spacer zniknie u wszystkich opiekunów po synchronizacji."
                                  : "Trasa i jej dane zostaną usunięte z dziennika na tym iPhonie."))
        }
        .alert(AppLanguage.text("Usuwanie aktywności"), isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: {
            Text(deletionError ?? "")
        }
    }

    private func editAction(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showsMetricsEditor = true
            } label: {
                Label(AppLanguage.text("Edytuj czas i dystans"), systemImage: "pencil")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(model.isSyncingMetrics(walk.id))

            if (walk.hasEditedMetrics || editedMetrics), model.hasSyncedMetrics(walk) {
                Label(AppLanguage.text("Zmiany nie aktualizują wcześniej zsynchronizowanych kopii spaceru."),
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(TrailColor.muted)
            }
        }
    }

    @ViewBuilder
    private func exportActions(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if walk.syncStatus != .synced {
                if model.stravaConnected {
                    Button {
                        exportError = model.sendToStrava(walk.id)
                    } label: {
                        Label(AppLanguage.text(walk.stravaID != nil ? "Ponów wyciszenie w Stravie"
                              : walk.syncStatus == .processing ? "Sprawdź wysyłkę do Stravy" : "Wyślij do Stravy"),
                              systemImage: "arrow.up.right.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.syncing.isEmpty || model.changingStrava)
                    if model.syncing.contains(walk.id) { ProgressView() }
                    if walk.syncStatus == .failed, let message = walk.syncMessage {
                        Text(message).font(.footnote).foregroundStyle(TrailColor.rust)
                    }
                } else {
                    NavigationLink {
                        StravaSettings(model: model)
                    } label: {
                        Label(AppLanguage.text("Połącz Stravę, aby wysłać spacer"), systemImage: "link")
                    }
                    .buttonStyle(.bordered)
                }
            }
            if model.hasAppleFitness, walk.fitnessExport?.needsExport != false {
                Button {
                    exportError = nil
                    Task { exportError = await model.sendToFitness(walk.id) }
                } label: {
                    Label(AppLanguage.text("Zapisz w Apple Fitness"), systemImage: "figure.walk.circle")
                }
                .buttonStyle(.bordered)
                .disabled(model.changingFitness || !model.fitnessSyncing.isEmpty)
                if model.fitnessSyncing.contains(walk.id) { ProgressView() }
            }
            if let exportError { Text(exportError).font(.footnote).foregroundStyle(TrailColor.rust) }
        }
    }

    private func summary(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(model.sharing.dogName(for: walk), systemImage: "pawprint")
            Label(model.sharing.caregiver(for: walk), systemImage: "person")
            Label(walk.started.formatted(.dateTime.day().month(.wide).year().hour().minute()),
                  systemImage: "calendar")
                .font(.subheadline)
                .foregroundStyle(TrailColor.muted)
            HStack(spacing: 16) {
                metric(TrailFormat.kilometers(walk.distance) + " km", title: AppLanguage.text("Dystans"))
                metric(TrailFormat.clock(walk.elapsed), title: AppLanguage.text("Czas"))
            }
        }
        .padding(16)
        .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
        .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(TrailColor.border) }
    }

    private func metric(_ value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.footnote).foregroundStyle(TrailColor.muted)
            Text(value).font(.system(.title2, design: .rounded, weight: .bold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func route(_ walk: Walk) -> some View {
        let coordinates = walk.points.map {
            CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(AppLanguage.text("Trasa GPS"))
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let start = coordinates.first {
                Map {
                    let segments = walk.routeSegments
                    ForEach(segments.indices, id: \.self) { index in
                        let segment = segments[index].map {
                            CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
                        }
                        if segment.count > 1 {
                            MapPolyline(coordinates: segment)
                                .stroke(TrailColor.pine, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        }
                    }
                    if coordinates.count > 1, let end = coordinates.last {
                        Marker(AppLanguage.text("Koniec"), systemImage: "stop.fill", coordinate: end).tint(TrailColor.rust)
                    }
                    Marker(coordinates.count == 1 ? AppLanguage.text("Punkt GPS") : "Start", systemImage: "location.fill", coordinate: start)
                        .tint(TrailColor.pine)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 19))
                .accessibilityLabel(AppLanguage.text("Mapa zapisanej trasy"))
            } else {
                Label(AppLanguage.text("Brak zapisanych punktów GPS"), systemImage: "location.slash")
                    .font(.subheadline)
                    .foregroundStyle(TrailColor.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
            }
        }
    }

    private var deleteButton: some View {
        let syncing = model.syncing.contains(walkID) || model.fitnessSyncing.contains(walkID)
        return VStack(alignment: .leading, spacing: 6) {
            Button(role: .destructive) {
                confirmsDeletion = true
            } label: {
                Label(AppLanguage.text("Usuń z dziennika"), systemImage: "trash")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(syncing)

            if syncing {
                Text(AppLanguage.text("Usuwanie będzie dostępne po zakończeniu synchronizacji."))
                    .font(.footnote)
                    .foregroundStyle(TrailColor.muted)
            }
        }
    }
}


private struct WalkMetricsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var hours: String
    @State private var minutes: String
    @State private var seconds: String
    @State private var kilometers: String
    @State private var saveError: String?
    private let initialSeconds: Int
    private let initialKilometers: String
    private let hasSyncedMetrics: Bool
    private let save: (TimeInterval?, Double?) -> String?

    init(walk: Walk, hasSyncedMetrics: Bool, save: @escaping (TimeInterval?, Double?) -> String?) {
        initialSeconds = Int(walk.elapsed)
        initialKilometers = (walk.distance / 1_000).formatted(
            .number.grouping(.never).precision(.fractionLength(0...6)).locale(AppLanguage.locale)
        )
        _hours = State(initialValue: String(initialSeconds / 3_600))
        _minutes = State(initialValue: String(initialSeconds / 60 % 60))
        _seconds = State(initialValue: String(initialSeconds % 60))
        _kilometers = State(initialValue: initialKilometers)
        self.hasSyncedMetrics = hasSyncedMetrics
        self.save = save
    }

    private var duration: Int? {
        guard let h = Int(hours), (0...999).contains(h),
              let m = Int(minutes), (0...59).contains(m),
              let s = Int(seconds), (0...59).contains(s) else { return nil }
        return h * 3_600 + m * 60 + s
    }

    private func meters(_ input: String) -> Double? {
        Double(input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
            .map { $0 * 1_000 }
    }

    private var validEdits: Bool {
        guard let duration, let distance = meters(kilometers) else { return false }
        let elapsedChanged = duration != initialSeconds
        let distanceChanged = distance != meters(initialKilometers)
        return (elapsedChanged || distanceChanged)
            && (!elapsedChanged || Walk.editableElapsed.contains(Double(duration)))
            && (!distanceChanged || Walk.editableDistance.contains(distance))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(AppLanguage.text("Czas")) {
                    numberField("Godziny", text: $hours)
                    numberField("Minuty", text: $minutes)
                    numberField("Sekundy", text: $seconds)
                }
                Section {
                    LabeledContent(AppLanguage.text("Dystans (km)")) {
                        TextField(AppLanguage.text("Dystans (km)"), text: $kilometers)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                } footer: {
                    if hasSyncedMetrics {
                        Text(AppLanguage.text("Zmiany nie aktualizują wcześniej zsynchronizowanych kopii spaceru."))
                    }
                }
                if let saveError {
                    Text(saveError).foregroundStyle(TrailColor.rust)
                }
            }
            .navigationTitle(AppLanguage.text("Edytuj czas i dystans"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.text("Anuluj")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLanguage.text("Zapisz")) { commit() }.disabled(!validEdits)
                }
            }
        }
    }

    private func numberField(_ title: String, text: Binding<String>) -> some View {
        LabeledContent(AppLanguage.text(title)) {
            TextField(AppLanguage.text(title), text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
        }
    }

    private func commit() {
        guard validEdits, let duration, let distance = meters(kilometers) else { return }
        let elapsedEdit = duration == initialSeconds ? nil : Double(duration)
        let distanceEdit = distance == meters(initialKilometers) ? nil : distance
        if let error = save(elapsedEdit, distanceEdit) { saveError = error }
        else { dismiss() }
    }
}
