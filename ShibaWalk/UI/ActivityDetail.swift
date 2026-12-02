import MapKit
import SwiftUI

struct ActivityDetail: View {
    @ObservedObject var model: WalkModel
    let walkID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDeletion = false
    @State private var deletionError: String?

    var body: some View {
        NavigationStack {
            if let walk = model.walks.first(where: { $0.id == walkID }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary(walk)
                        route(walk)
                        deleteButton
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
                        Button("Gotowe") { dismiss() }
                    }
                }
            }
        }
        .confirmationDialog("Usunąć aktywność?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Usuń z dziennika", role: .destructive) {
                if let error = model.deleteWalk(walkID) { deletionError = error }
                else { dismiss() }
            }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Trasa i jej dane zostaną usunięte z dziennika na tym iPhonie.")
        }
        .alert("Usuwanie aktywności", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: {
            Text(deletionError ?? "")
        }
    }

    private func summary(_ walk: Walk) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(walk.started.formatted(.dateTime.day().month(.wide).year().hour().minute()),
                  systemImage: "calendar")
                .font(.subheadline)
                .foregroundStyle(TrailColor.muted)
            HStack(spacing: 16) {
                metric(TrailFormat.kilometers(walk.distance) + " km", title: "Dystans")
                metric(TrailFormat.clock(walk.elapsed), title: "Czas")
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
            Text("Trasa GPS")
                .font(.system(.title2, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let start = coordinates.first {
                Map {
                    if coordinates.count > 1, let end = coordinates.last {
                        MapPolyline(coordinates: coordinates)
                            .stroke(TrailColor.pine, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                        Marker("Koniec", systemImage: "stop.fill", coordinate: end).tint(TrailColor.rust)
                    }
                    Marker(coordinates.count == 1 ? "Punkt GPS" : "Start", systemImage: "location.fill", coordinate: start)
                        .tint(TrailColor.pine)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 19))
                .accessibilityLabel("Mapa zapisanej trasy")
            } else {
                Label("Brak zapisanych punktów GPS", systemImage: "location.slash")
                    .font(.subheadline)
                    .foregroundStyle(TrailColor.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(TrailColor.paper, in: RoundedRectangle(cornerRadius: 19))
            }
        }
    }

    private var deleteButton: some View {
        let syncing = model.syncing.contains(walkID)
        return VStack(alignment: .leading, spacing: 6) {
            Button(role: .destructive) {
                confirmsDeletion = true
            } label: {
                Label("Usuń z dziennika", systemImage: "trash")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(syncing)

            if syncing {
                Text("Usuwanie będzie dostępne po zakończeniu synchronizacji.")
                    .font(.footnote)
                    .foregroundStyle(TrailColor.muted)
            }
        }
    }
}
