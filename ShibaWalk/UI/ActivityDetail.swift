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
    @State private var confirmsStravaPrivacy = false

    var body: some View {
        NavigationStack {
            if let walk = activity {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(walk)
                        if model.sharing.isOwn(walk), walk.routeSegments.contains(where: { $0.count >= 2 }) {
                            NavigationLink {
                                PublishWalkView(store: model.sharing, walk: walk)
                            } label: {
                                Label(AppLanguage.text("Publikuj trasę"), systemImage: "globe.europe.africa")
                            }
                            .buttonStyle(TrailButton())
                            .accessibilityIdentifier("open-route-publisher")
                        }
                        if model.sharing.isOwn(walk), model.canUseStrava(walk) {
                            exportActions(walk)
                        }
                        route(walk)
                        if model.sharing.isOwn(walk) { deleteButton }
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

    @ViewBuilder
    private func exportActions(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if walk.syncStatus != .synced {
                if model.stravaConnected {
                    Button {
                        if model.needsPrivateStravaConfirmation(for: walk) {
                            confirmsStravaPrivacy = true
                        } else {
                            exportError = model.sendToStrava(walk.id)
                        }
                    } label: {
                        Label(AppLanguage.text(walk.syncStatus == .processing ? "Sprawdź wysyłkę do Stravy" : "Wyślij do Stravy"),
                              systemImage: "arrow.up.right.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.syncing.isEmpty || model.changingStrava)
                    .confirmationDialog(AppLanguage.text("Potwierdź prywatność w Stravie"),
                                        isPresented: $confirmsStravaPrivacy, titleVisibility: .visible) {
                        Button(AppLanguage.text("Mam ustawione Tylko Ty — wyślij")) {
                            guard model.needsPrivateStravaConfirmation(for: walk) else { return }
                            exportError = model.sendToStrava(walk.id, confirmedStravaPrivacy: true)
                        }
                        Button(AppLanguage.text("Anuluj"), role: .cancel) {}
                    } message: {
                        Text(AppLanguage.text("Potwierdź, że domyślna widoczność aktywności na Twoim koncie Strava to „Tylko Ty”. Potwierdzenie dotyczy tylko tego spaceru."))
                    }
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
